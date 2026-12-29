import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A window on one half or one quarter of the screen, two side by side, an application hidden: macOS does it, and no screen shows a control
/// for it. Every application here is invented.
@Suite("Windows placed and hidden")
struct WindowRequestTests {
    private static func app(_ name: String, _ id: String, _ others: [String] = []) -> InstalledApp {
        InstalledApp(displayName: name, bundleID: id, path: "/Applications/\(name).app", alternateNames: others)
    }

    private static let installed = InstalledAppsCatalog(initialApps: [
        app("Lumora", "com.example.lumora"), app("Bloco Azul", "com.example.blue"), app("Cartas", "com.example.letters", ["Letters"]),
    ])
    private static let finder = CitedApplicationFinder(applications: installed, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
    private static let front = AppRef(bundleID: "com.example.lumora", name: "Lumora", pid: 7)

    /// The same requests on every system, by the names of the Mac's keys.
    private func lines(_ request: String, front: AppRef = front, applications: CitedApplicationFinder = finder) -> [String]? {
        func lines(on system: HostSystem) -> [String]? {
            WindowRequest.actions(for: request, front: front, applications: applications, on: system)?.compactMap { try? $0.line(on: system) }
        }
        let onAMac = lines(on: .mac)
        #expect(lines(on: .windows) == onAMac?.map(Self.onWindows), "\(request)")
        #expect(lines(on: .linux) == onAMac, "\(request)")
        return onAMac
    }

    /// What does there what `line` does on a Mac. No key has it: Ctrl+H is the history of a browser, and Ctrl with an arrow goes back a word.
    private static func onWindows(_ line: String) -> String {
        [left: "press window-left", right: "press window-right", hide: "press hide-app"][line] ?? line
    }

    private static let left = "press ctrl+fn+left", right = "press ctrl+fn+right", hide = "press cmd+h"

    // MARK: The words

    @Test("One half of the screen, for an application or for the window in front", arguments: [
        ("Põe o Lumora na esquerda.", [left]), ("lumora na metade direita da tela", [right]), ("E o Cartas na direita.", ["open \"Cartas\"", right]),
        ("joga essa janela pra direita", [right]), ("abre o Bloco Azul do lado esquerdo, por favor", ["open \"Bloco Azul\"", left]),
        ("agora encosta a janela do Cartas à esquerda", ["open \"Cartas\"", left]),
        ("Open my Bloco Azul app on the left", ["open \"Bloco Azul\"", left]), ("Put Lumora on the left.", [left]), ("And Letters on the right.", ["open \"Cartas\"", right]), ("move this window to the right half of the screen", [right]),
        ("can you snap this window left", [left]),
        // As recognizers write them.
        ("abre o bloco azul na esquerda", ["open \"Bloco Azul\"", left]), ("abre um bloco azul na esquerda", ["open \"Bloco Azul\"", left]),
        ("open the bloco azul on the left", ["open \"Bloco Azul\"", left]),
    ])
    func oneHalf(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    /// The others have one name on both systems.
    private static func named(_ place: WindowPlace) -> String { "press window-" + ["topLeft": "top-left", "topRight": "top-right", "bottomLeft": "bottom-left", "bottomRight": "bottom-right"][place.rawValue, default: place.rawValue] }

    @Test("The other places, for any application and for the window in front", arguments: [
        ("Põe o Lumora em cima", [.top]), ("lumora embaixo", [.bottom]), ("Lumora em baixo.", [.bottom]), ("joga essa janela na parte de cima da tela", [.top]),
        ("coloca o Lumora na metade de baixo", [.bottom]), ("põe o Lumora no topo", [.top]), ("deixa o Lumora na metade de cima", [.top]),
        ("pode pôr o Lumora embaixo?", [.bottom]), ("can you put Lumora at the bottom?", [.bottom]), ("deixa essa janela no topo da tela", [.top]), ("deixa o Lumora embaixo", [.bottom]),
        ("põe o Lumora no canto superior direito", [.topRight]), ("Lumora no canto de cima à direita", [.topRight]), ("manda a janela pro canto inferior esquerdo", [.bottomLeft]),
        ("põe o Lumora em cima à esquerda, por favor", [.topLeft]), ("joga o Lumora na direita embaixo", [.bottomRight]),
        ("put Lumora at the top", [.top]), ("Lumora on the top half", [.top]), ("move this window to the bottom half of the screen", [.bottom]),
        ("put Lumora at the bottom of the screen", [.bottom]), ("put Lumora in the top right corner", [.topRight]), ("snap this window top-left", [.topLeft]),
        ("can you move my Lumora app to the bottom right corner of my screen", [.bottomRight]), ("keep Lumora on the top half", [.top]),
    ] as [(String, [WindowPlace])])
    func otherPlaces(_ request: String, _ places: [WindowPlace]) { #expect(lines(request) == places.map(Self.named)) }

    @Test("Several at once, each in its place", arguments: [
        ("Lumora em cima, Cartas embaixo", ["press window-top", "open \"Cartas\"", "press window-bottom"]),
        ("abre o Bloco Azul em cima e o Cartas embaixo", ["open \"Bloco Azul\"", "press window-top", "open \"Cartas\"", "press window-bottom"]),
        ("put Lumora on the left and Letters in the bottom right corner", [left, "open \"Cartas\"", "press window-bottom-right"]),
    ])
    func several(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    /// The recognizer writes "?" for an order said with the voice going up.
    @Test("With a question mark, an order is one", arguments: [
        ("esconde o Lumora?", [hide]), ("esconde o Cartas?", ["open \"Cartas\"", hide]), ("hide this window?", [hide]),
        ("Lumora e Cartas lado a lado?", [left, "open \"Cartas\"", right]), ("Lumora and Letters side by side?", [left, "open \"Cartas\"", right]),
        ("Lumora na direita?", [right]), ("Lumora on the left?", [left]), ("põe o Lumora na direita?", [right]),
        ("põe o Lumora embaixo?", ["press window-bottom"]), ("put Lumora in the top right corner?", ["press window-top-right"]),
        ("põe o Lumora em cima, Cartas embaixo?", ["press window-top", "open \"Cartas\"", "press window-bottom"]),
        ("põe o Lumora na direita, não, na esquerda?", [left]),
    ] as [(String, [String])])
    func askedAsAnOrder(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    @Test("The place said last is the one", arguments: [
        ("põe o Lumora na direita, não, na esquerda", [left]), ("põe o Lumora na direita não na esquerda", [left]), ("Lumora na direita, aliás, na esquerda", [left]),
        ("põe o Lumora na direita, quer dizer, em cima", ["press window-top"]), ("põe o Lumora na direita, não, na verdade no canto superior esquerdo", ["press window-top-left"]),
        ("põe o Lumora na direita, não, põe na esquerda", [left]), ("põe o Lumora na direita, não, embaixo, não, na esquerda", [left]),
        ("Lumora na esquerda e Cartas na direita, não, embaixo", [left, "open \"Cartas\"", "press window-bottom"]),
        ("abre o Bloco Azul na direita, não, na esquerda", ["open \"Bloco Azul\"", left]), ("põe o Lumora na direita, não na esquerda", [right]),
        ("put Lumora on the right, no, on the left", [left]), ("put Lumora on the right no on the left", [left]), ("put Lumora on the right, I mean the left", [left]),
        ("put Lumora on the right, not on the left", [right]), ("put Lumora on the right, actually at the top", ["press window-top"]),
    ])
    func saidAgain(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    /// Above another window, over all of them, further up a page: none is a place on the screen.
    @Test("What only sounds like it goes to whoever reads the screen", arguments: [
        "põe o Lumora em cima do Cartas", "deixa a janela sempre em cima", "deixa a janela em cima", "deixa o Lumora no topo", "deixa o Lumora em cima de tudo",
        "põe o título em cima", "põe a foto embaixo do texto", "coloca a música lá em cima", "coloca o Lumora lá em cima", "abre o link de cima", "clica no botão de baixo",
        "volume lá embaixo", "põe o Lumora no topo da lista", "põe o Lumora embaixo da pasta Cartas", "põe o Lumora em cima do", "abre o Lumora em cima da",
        "põe as cartas embaixo", "põe os lumora em cima", "põe o Lumora pra cima", "joga o Lumora pra baixo", "o Lumora de cima", "põe a janela de cima", "abre a janela de baixo",
        "Lumora em cima, Cartas embaixo?", "Lumora embaixo?", "Lumora on the top half?", "a janela tá embaixo?", "“põe o Lumora embaixo”", "\"put Lumora on the left\"", "\"put Lumora at the bottom\"",
        "\"esconde o Lumora\"", "“põe o Lumora na direita”", "«Lumora na direita»", "\"Lumora e Cartas lado a lado\"", "\"esconde o Lumora?\"", "\"divide a tela entre o Lumora e o Cartas\"",
        "é o Lumora na direita?", "É o Lumora na direita?", "é o Lumora na esquerda", "é o Lumora embaixo?",
        "põe o Lumora na direita, não, o Cartas", "põe o Lumora na direita, não", "põe o Lumora na direita, não, em cima do Cartas", "põe o Lumora na direita, não, na esquerda do Cartas", "põe o Lumora no canto", "põe o Lumora no canto direito", "põe o Lumora em cima e o texto embaixo", "fixa o Lumora no topo", "rola até em cima", "vai pro topo",
        "abre o de cima", "em cima", "embaixo", "põe em cima", "o texto embaixo", "sobe o Lumora pro topo da página",
        "put Lumora on top of Letters", "keep the window on top", "keep this window on the top", "put Lumora on top", "put the title at the top", "put the photo at the bottom of the text",
        "turn the music up to the top", "open the top link", "open the link at the top", "click the bottom button", "volume at the bottom", "put Lumora at the top of the list",
        "put the letters at the bottom", "put Lumora in the corner", "put Lumora in the right corner", "scroll to the top", "go to the bottom", "Lumora top right",
        "put Lumora at the bottom of", "put it at the top", "open the top right one",
        // What follows the opening names something else, asks for something else, or goes on.
        "abre o Bloco Azul e põe as fotos na direita", "abre o Bloco Azul e põe o título em cima", "abre o Bloco Azul e escreve na direita",
        "abre o Bloco Azul e põe na direita o que está escrito", "abre o Bloco Azul e põe na lista", "abre o Bloco Azul e põe o Cartas na direita",
        "fecha o Lumora e põe na direita", "abre o link e põe na direita", "abre o Bloco Azul e deixa em cima",
        "open Bloco Azul and put it right", "open Bloco Azul and keep it on top", "open Bloco Azul and put the photo on the right", "close Lumora and put it on the left",
    ])
    func notAPlace(_ request: String) { #expect(lines(request) == nil) }

    private static func browsers(_ request: String, front: AppRef, isOpen: Bool = false, on system: HostSystem) -> [String]? {
        let apps = InstalledAppsCatalog(initialApps: [app("Lumora", "com.example.lumora"), app("Safari", "com.apple.Safari"), app("Google Chrome", "com.google.Chrome")])
        let resolver = DefaultBrowserApplicationResolver(base: apps, defaultBrowser: { FastPathApplication(displayName: "Google Chrome", bundleID: "com.google.Chrome") })
        let finder = CitedApplicationFinder(applications: resolver) { Set(["com.example.lumora", front.bundleID!] + (isOpen ? ["com.google.Chrome"] : [])) }
        return WindowRequest.actions(for: request, front: front, applications: finder, on: system)?.compactMap { try? $0.line(on: system) }
    }

    @Test("The browser is the one in front, and with none there the one of the system, which opens", arguments: [
        ("põe o navegador na direita", [right]), ("coloca o browser em cima", ["press window-top"]), ("put the browser on the left", [left]),
        ("navegador na esquerda", [left]), ("abre o meu navegador no canto superior direito", ["press window-top-right"]), ("open my browser on the right", [right]),
    ])
    func theBrowser(_ request: String, _ placed: [String]) {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9)
        #expect(Self.browsers(request, front: safari, on: .mac) == placed)
        #expect(Self.browsers(request, front: Self.front, on: .mac) == ["open \"Google Chrome\""] + placed)
        #expect(Self.browsers(request, front: Self.front, on: .windows) == ["open \"Google Chrome\""] + placed.map(Self.onWindows))
        #expect(lines(request) == nil, "nobody says which one is the browser")
    }

    @Test("The default browser is the one of the system, also with another in front", arguments: [
        ("põe o navegador padrão na direita", right), ("abre o meu navegador padrão na esquerda", left), ("put my default browser on the left", left), ("the default browser on the right", right),
    ])
    func theDefaultBrowser(_ request: String, _ placed: String) {
        for front in [AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9), Self.front] {
            #expect(Self.browsers(request, front: front, on: .mac) == ["open \"Google Chrome\"", placed])
        }
        #expect(Self.browsers(request, front: AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 9), on: .mac) == [placed])
    }

    @Test("The browser is hidden and stands beside another application too")
    func theBrowserElsewhere() {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9)
        #expect(Self.browsers("esconde o navegador", front: safari, on: .mac) == [Self.hide])
        #expect(Self.browsers("hide the browser", front: Self.front, isOpen: true, on: .mac) == ["open \"Google Chrome\"", Self.hide])
        #expect(Self.browsers("esconde o navegador", front: Self.front, on: .mac) == nil, "one that is closed has nothing to hide")
        #expect(Self.browsers("põe o navegador e o Lumora lado a lado", front: safari, on: .mac) == [Self.left, "open \"Lumora\"", Self.right])
        #expect(Self.browsers("the browser and Lumora side by side", front: Self.front, on: .mac) == ["open \"Google Chrome\"", Self.left, "open \"Lumora\"", Self.right])
        for split in ["divide a tela entre o navegador e o Lumora", "split the screen between my browser and Lumora", "navegador de um lado e Lumora do outro"] {
            #expect(Self.browsers(split, front: safari, on: .mac) == [Self.left, "open \"Lumora\"", Self.right], "\(split)")
        }
        for other in ["põe o navegador de arquivos na direita", "põe a aba do navegador na direita", "put the browser history on the left"] {
            #expect(Self.browsers(other, front: safari, on: .mac) == nil, "\(other)")
        }
    }

    @Test("Opened, and put in its place by what is said next", arguments: [
        ("abre o Bloco Azul e põe na direita", ["open \"Bloco Azul\"", right]), ("Abre o Bloco Azul e coloca ele na esquerda.", ["open \"Bloco Azul\"", left]),
        ("abre o Bloco Azul e depois põe a janela em cima", ["open \"Bloco Azul\"", "press window-top"]), ("abra o Cartas, e joga essa janela pra direita", ["open \"Cartas\"", right]),
        ("abre o Lumora e põe na direita", [right]),
        ("abre o Bloco Azul e põe na direita e o Cartas na esquerda", ["open \"Bloco Azul\"", right, "open \"Cartas\"", left]),
        ("open Bloco Azul and put it on the right", ["open \"Bloco Azul\"", right]), ("open Letters and then snap the window to the left", ["open \"Cartas\"", left]),
    ])
    func openedThenPlaced(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    @Test("Two windows, each on its side", arguments: [
        "põe o Lumora na esquerda e o Cartas na direita", "abre o Lumora e o Cartas lado a lado", "deixa Lumora e Cartas um do lado do outro",
        "put Lumora on the left and Letters on the right", "Lumora and Letters side by side",
        "Lumora à esquerda, Cartas à direita", "Lumora on the left, Letters on the right", "coloca Lumora e Cartas lado a lado pra mim",
        "put Lumora and Letters side by side for me", "divide a tela entre o Lumora e o Cartas", "divide a tela entre o Lumora e o Cartas, por favor",
        "split the screen between Lumora and Letters", "please split the screen between Lumora and Letters for me",
        "põe o Lumora de um lado e o Cartas do outro", "deixa o Lumora num lado e o Cartas no outro lado", "put Lumora on one side and Letters on the other",
    ])
    func sideBySide(_ request: String) { #expect(lines(request) == [Self.left, "open \"Cartas\"", Self.right]) }

    @Test("An application or a window out of the way", arguments: [
        ("Esconde o Lumora.", [hide]), ("oculta essa janela", [hide]), ("esconde o cartas", ["open \"Cartas\"", hide]),
        ("Hide Lumora", [hide]), ("please hide this window", [hide]), ("hide Letters now", ["open \"Cartas\"", hide]),
    ])
    func hides(_ request: String, _ expected: [String]) { #expect(lines(request) == expected) }

    @Test("Anything else on one side goes to whoever reads the screen", arguments: [
        "põe o texto na esquerda", "alinha isso à direita", "põe isso na esquerda", "arrasta a foto pra direita", "vira à direita", "passa pra esquerda",
        "clica no Lumora na direita", "põe o Lumora na esquerda e o texto na direita", "põe o Lumora na esquerda da planilha", "põe o bloco azul na esquerda", "abre uma janela na esquerda",
        "esconde os comentários", "esconde isso", "esconde o Bloco Azul", "põe o texto e a foto lado a lado", "o Lumora ficou à esquerda no mercado",
        "put France on the map", "put the text on the left", "scroll right", "move the picture to the right", "hide the comments", "hide this", "turn left",
        "Lumora left", "", "abre o Lumora", "divide a tela", "divide a tela entre o Lumora e o texto", "divide a conta entre o Lumora e o Cartas",
        "divide a tela entre o Lumora, o Cartas e o Safari", "split the screen", "split the bill between Lumora and Letters", "split the screen between Lumora and the text",
        "divide a tela entre o Lumora e o Cartas?", "Lumora de um lado e Cartas do outro?", "split the screen between Lumora and Letters?", "“split the screen between Lumora and Letters”",
        "põe o Lumora de um lado", "põe o Lumora do outro lado", "o Lumora de um lado e o texto do outro", "put Lumora on the other side",
        "put Lumora and Letters on the other side", "põe o Lumora e o Cartas do outro lado", "Lumora à esquerda, texto à direita", "esconde isso pra mim", "pra mim", "for me",
        "por que a tela se divide entre o Lumora e o Cartas?", "como divide a tela entre o Lumora e o Cartas?",
        "Lumora à esquerda, Cartas à direita?", "Lumora on the left, Letters on the right?", "“Lumora on the left, Letters on the right”", "Lumora and Letters side by side for me?",
        // The grammar has these, and looks for a panel of that name first.
        "esconde o Lumora pra mim", "hide Letters for me",
    ])
    func nearMisses(_ request: String) { #expect(lines(request) == nil) }

    // MARK: "Ele", "it"

    @Test("With nothing named, \"ele\" and \"it\" are the window in front", arguments: [
        ("Coloca ele na direita.", right), ("Coloca ele na esquerda.", left), ("coloque ele à direita", right), ("põe ela pra esquerda", left),
        ("bota ele na direita", right), ("joga ela pra direita", right), ("deixa ele na direita", right), ("arrasta ele para a direita", right),
        ("move ela à esquerda", left), ("manda ele pra direita", right), ("E coloca ele à direita.", right), ("e coloca ele na direita", right), ("e deixa ele na esquerda", left), ("pode colocar ele na direita, por favor", right),
        ("coloca ele na direita?", right), ("coloca ele na direita, não, na esquerda", left), ("coloca ele na metade direita da tela", right),
        ("put it on the right", right), ("move it to the left", left), ("can you drag it to the right", right), ("And put it on the left.", left),
        // Dragging says it with no object at all.
        ("arrasta para a direita", right), ("Arrasta pra esquerda.", left), ("arraste para a direita", right), ("pode arrastar pra direita", right),
        ("drag to the left", left),
    ])
    func theFrontByAPronoun(_ request: String, _ expected: String) { #expect(lines(request) == [expected]) }

    @Test("An order said just now, or thrown to a side, with no object, is the window in front", arguments: [
        ("Agora põe na esquerda.", Self.left), ("agora coloca na direita", Self.right), ("joga pra esquerda", Self.left),
        ("now put it on the left", Self.left), ("agora joga para a direita", Self.right), ("now throw it to the left", Self.left),
        ("Agora arrasta para a direita.", Self.right), ("agora coloca na metade esquerda da tela", Self.left),
    ] as [(String, String)])
    func theFrontByATimeLedOrder(_ request: String, _ expected: String) { #expect(lines(request) == [expected]) }

    @Test("A verb heard as the first person, next to a place, is the order", arguments: [
        ("Abre o Terminal e coloco ele na direita.", ["open \"Terminal\"", Self.right]), ("Abre o Terminal e boto ele na esquerda.", ["open \"Terminal\"", Self.left]),
        ("coloco ele na direita", [Self.right]), ("boto ele na esquerda", [Self.left]), ("jogo ela pra direita", [Self.right]),
    ] as [(String, [String])])
    func heardAsFirstPerson(_ request: String, _ expected: [String]) {
        // "Terminal" is installed on the Mac, and the catalog of this test has it by its name.
        let apps = InstalledAppsCatalog(initialApps: Self.installed.snapshot() + [
            Self.app("Terminal", "com.example.terminal"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.letters"] })
        #expect(lines(request, applications: finder) == expected)
    }

    @Test("A first-person verb next to a place that is not a window stays for whoever reads the screen", arguments: [
        "coloco o texto na direita da tabela", "coloco o texto na direita", "boto o texto na esquerda", "coloco o texto na direita do título",
    ])
    func firstPersonElsewhere(_ request: String) { #expect(lines(request) == nil) }

    @Test("A piece of a name is the application in front when exactly one open one answers to it", arguments: [
        ("Coloca a calcu na direita", ["open \"Calculadora\"", Self.right]), ("coloca a calcu na esquerda", ["open \"Calculadora\"", Self.left]),
        ("put the calcu on the right", ["open \"Calculadora\"", Self.right]),
    ] as [(String, [String])])
    func aPieceOfAnOpenName(_ request: String, _ expected: [String]) {
        let apps = InstalledAppsCatalog(initialApps: [
            Self.app("Calculadora", "com.example.calc"), Self.app("Lumora", "com.example.lumora"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.calc", "com.example.lumora"] })
        #expect(lines(request, applications: finder) == expected)
        #expect(lines(request, front: AppRef(bundleID: "com.example.calc", name: "Calculadora", pid: 12), applications: finder) == [expected.last!])
    }

    @Test("A piece of a name that two open applications answer to, or that only a closed one answers to, is none", arguments: [
        "Coloca a calcu na direita", "coloca a maresia na direita", "coloca a calcu na esquerda",
    ])
    func aPieceThatIsNotOneOpenApp(_ request: String) {
        let apps = InstalledAppsCatalog(initialApps: [
            Self.app("Calculadora", "com.example.calc"), Self.app("Maresia Nova", "com.example.tide.new"), Self.app("Maresia Velha", "com.example.tide.old"),
            Self.app("Lumora", "com.example.lumora"),
        ])
        let finder = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.tide.new", "com.example.tide.old"] })
        #expect(lines(request, applications: finder) == nil)
        let onlyClosed = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora"] })
        #expect(lines("Coloca a calcu na direita", applications: onlyClosed) == nil)
        let onlyOneOpen = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.tide.new", "com.example.lumora"] })
        #expect(lines("Coloca a maresia na direita", applications: onlyOneOpen) == ["open \"Maresia Nova\"", Self.right])
    }

    @Test("The pronoun goes to every place", arguments: WindowPlace.allCases)
    func theFrontAnywhere(_ place: WindowPlace) {
        let expected = [place == .left ? Self.left : place == .right ? Self.right : Self.named(place)]
        // "Em cima" and "at the top" alone may be of a list or of a page: the half of the screen is said.
        #expect(lines("coloca ele \(place == .top ? "na metade de cima" : place.said(english: false))") == expected)
        #expect(lines("put it \(place == .top ? "on the top half" : place.said(english: true))") == expected)
    }

    @Test("A pronoun or a drag that says more than a place for the window goes to whoever reads the screen", arguments: [
        "coloca ele na direita do texto", "coloca ele na esquerda da planilha", "coloca ele embaixo da tabela", "coloca ele em cima", "coloca ele no topo",
        "coloca ele em cima do texto", "deixa ele em cima", "coloca ele na direita e escreve", "coloca ele e o texto na direita", "não coloca ele na direita",
        "\"coloca ele na direita\"", "ele na direita", "ele ficou na direita", "abre ele na direita", "open it on the right", "passa ele pra esquerda",
        "põe isso na direita", "put this on the right", "put it right", "put it at the top", "coloca na direita", "move to the right", "drag right",
        "arrasta pra cima", "arrasta pra baixo", "arrasta o texto para a direita", "drag the file to the right", "arrasta para a direita da planilha",
        // With no object, dragging says where to: "o da direita" is the thing dragged, and "da esquerda" where it comes from.
        "arrasta o da direita", "arrasta da esquerda", "drag the right half",
    ])
    func notTheWindow(_ request: String) { #expect(lines(request) == nil) }

    // MARK: An application called by a piece of its name

    private static let pieces = InstalledAppsCatalog(initialApps: [
        app("Lumora", "com.example.lumora"), app("Ventaniax", "com.example.wind"),
        app("Maresia Nova", "com.example.tide.new"), app("Maresia Velha", "com.example.tide.old"),
    ])
    private static let windy = AppRef(bundleID: "com.example.wind", name: "Ventaniax", pid: 11)
    private static let piecesFinder = CitedApplicationFinder(applications: pieces, openBundleIDs: { ["com.example.lumora"] })

    @Test("Asked to open and place it, a piece of the name is enough where it is enough to open", arguments: [
        ("Abre o ventania e coloca ele à direita.", right), ("Abre o ventania e deixe ele na direita.", right), ("abre o ventania na esquerda", left),
        ("open ventania and put it on the left", left), ("abre o ventan e depois põe a janela na direita", right), ("open the ventan and put it on the left", left),
    ])
    func openedByAPiece(_ request: String, _ placed: String) {
        #expect(lines(request, applications: Self.piecesFinder) == ["open \"Ventaniax\"", placed])
        #expect(lines(request, front: Self.windy, applications: Self.piecesFinder) == [placed], "in front already")
    }

    /// Nil: asked to open it, the grammar asks which one, or knows none.
    @Test("Who places the window finds what who opens finds, and nothing more", arguments: [
        ("ventania", "Ventaniax"), ("ventan", "Ventaniax"), ("maresia", nil), ("zumbido", nil), ("app do meu ventan", nil), ("meu ventan", nil),
    ] as [(String, String?)])
    func theSameAsTheOpening(_ name: String, _ found: String?) {
        let now = Date()
        let opening = FastPathEngine(appResolver: Self.pieces, system: .mac).evaluate(
            transcript: Transcript(id: UUID(), text: "abre o \(name)", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(opening.actions == (found.map { [.openApplication(name: $0)] } ?? []))
        #expect(lines("abre o \(name) na direita", applications: Self.piecesFinder) == found.map { ["open \"\($0)\"", Self.right] })
    }

    @Test("A piece of a name is no name where nothing is asked to open", arguments: [
        "põe o ventania na direita", "esconde o ventan", "o ventania na esquerda",
    ])
    func aPieceAlone(_ request: String) { #expect(lines(request, applications: Self.piecesFinder) == nil) }

    @Test("The new orders are local on the three systems and ask no model", arguments: [
        ("Agora põe na esquerda.", [left]), ("agora coloca na direita", [right]), ("joga pra esquerda", [left]),
        ("now put it on the left", [left]), ("Abre o Bloco Azul e coloco ele na direita.", ["open \"Bloco Azul\"", right]),
        ("Coloca a calcu na direita", ["open \"Calculadora\"", right]), ("put the calcu on the right", ["open \"Calculadora\"", right]),
    ] as [(String, [String])])
    func newOrdersAskNoModel(_ request: String, _ expected: [String]) async throws {
        let apps = InstalledAppsCatalog(initialApps: Self.installed.snapshot() + [Self.app("Calculadora", "com.example.calc")])
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        for system in HostSystem.allCases {
            var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: apps, system: system), generator: generator,
                                          plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)))
            engine.citedApplications = CitedApplicationFinder(applications: apps, openBundleIDs: { ["com.example.lumora", "com.example.calc"] })
            var transcript = RoutingFixtures.transcript(request)
            transcript.origin = .typed
            let decision = try await engine.route(transcript: transcript, snapshot: Self.screen(), screenImage: nil,
                                                  context: RouterSessionContext(sessionOpen: true), speculated: nil)
            guard case let .steps(steps, _, route) = decision else { Issue.record("not local on \(system): \(request)"); continue }
            #expect(route == .local && steps.allSatisfy { $0.origin == .fastPath })
            #expect(steps.compactMap { try? $0.action.line(on: system) } == (system == .windows ? expected.map(Self.onWindows) : expected), "\(request) on \(system)")
        }
        #expect(generator.recordedRequests().isEmpty)
    }

    @Test("What names something else than a window stays for whoever reads the screen, in any system", arguments: [
        "coloco o texto na direita da tabela", "põe na esquerda do título", "põe na esquerda do texto", "coloco o texto na direita", "boto o texto na esquerda",
    ])
    func whatNamesSomethingElseStays(_ request: String) async throws {
        let routed = try await route(request, menu: nil)
        #expect(routed.modelCalls > 0, "\(request)")
    }

    // MARK: The turn

    private static func screen(focused: Bool = true, front: AppRef = front) -> AccessibilitySnapshot {
        let field = ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", label: "Texto", isFocused: true, app: front)
        return AccessibilitySnapshot(app: front, elements: focused ? [field] : [], capturedAt: Date(timeIntervalSince1970: 0),
                                     focusedElement: focused ? field.id : nil)
    }

    /// The router of the application, which knows what is installed, with `front` on the screen.
    private static func engine(_ installed: InstalledAppsCatalog, front: AppRef, generator: FakeGeneratorProvider, on system: HostSystem) -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: installed, system: system), generator: generator,
                                      plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)))
        engine.citedApplications = CitedApplicationFinder(applications: installed, openBundleIDs: { Set([front.bundleID].compactMap { $0 }) })
        return engine
    }

    private func route(_ request: String, menu: Menu?, on system: HostSystem = .mac, installed: InstalledAppsCatalog? = nil, front: AppRef = front) async throws
        -> (decision: RouteDecision, modelCalls: Int) {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        var engine = installed.map { Self.engine($0, front: front, generator: generator, on: system) } ?? TurnRouterEngine(
            fastPath: FastPathEngine(system: system), generator: generator,
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: system == .windows, isLinux: system == .linux)))
        if installed == nil { engine.citedApplications = Self.finder }
        engine.menuCommand = menu
        var transcript = RoutingFixtures.transcript(request)
        transcript.origin = installed == nil ? .typed : .shortcut
        let decision = try await engine.route(transcript: transcript, snapshot: Self.screen(front: front), screenImage: nil,
                                              context: RouterSessionContext(sessionOpen: true), speculated: nil)
        return (decision, generator.recordedRequests().count)
    }

    @Test("No model is asked, whether or not an application has to come to the front first", arguments: [
        ("põe o Lumora na esquerda", [left]), ("abre o Cartas e o Lumora lado a lado", ["open \"Cartas\"", left, "open \"Lumora\"", right]),
        ("esconde o Cartas", ["open \"Cartas\"", hide]), ("put Letters on the right", ["open \"Cartas\"", right]), ("hide Lumora", [hide]),
        ("abre o Bloco Azul na direita", ["open \"Bloco Azul\"", right]),
    ])
    func needsNoModel(_ request: String, _ expected: [String]) async throws {
        for system in HostSystem.allCases {
            let routed = try await route(request, menu: nil, on: system)
            guard case let .steps(steps, _, route) = routed.decision else { Issue.record("not local"); return }
            #expect(route == .local && steps.allSatisfy { $0.origin == .fastPath } && routed.modelCalls == 0)
            #expect(steps.compactMap { try? $0.action.line(on: system) } == (system == .windows ? expected.map(Self.onWindows) : expected))
        }
    }

    /// Each of these went to the model, which dragged the window: it moved and stayed small. A place for the window also sizes it.
    private static let asSaid: [(request: String, front: AppRef, opens: String?, place: WindowPlace)] = [
        ("Abre o ventania e coloca ele à direita.", front, "Ventaniax", .right),
        ("Coloca ele na esquerda.", AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9), nil, .left),
        ("Coloca ele na direita.", front, nil, .right),
        ("Abre o ventania e deixe ele na direita.", front, "Ventaniax", .right),
        ("Coloca ele na direita.", windy, nil, .right),
    ]

    @Test("A whole turn asks no model, and its step is the place of the window", arguments: asSaid.indices)
    func aWholeTurn(_ index: Int) async throws {
        let said = Self.asSaid[index], generator = FakeGeneratorProvider(events: [.textDelta("done\n")]), executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: .init(router: InvokedRouter(engine: Self.engine(Self.pieces, front: said.front, generator: generator, on: .mac),
                                                      agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
                                gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: Self.screen(front: said.front)),
                                voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: Self.pieces, system: .mac)
        var transcript = RoutingFixtures.transcript(said.request)
        transcript.origin = .shortcut
        await coordinator.runTurn(transcript: transcript)
        let place = try Action.press(#require(said.place.keys(on: .mac)))
        #expect(await executor.executedSteps.map(\.action) == (said.opens.map { [.openApplication(name: $0)] } ?? []) + [place])
        #expect(generator.recordedRequests().isEmpty)
        await coordinator.stop()
    }

    /// The grammar opens the application and leaves the rest, which only places its window: read here again, with it in front.
    /// What brings the application forward, or never does.
    private actor Coming: FrontApplicationWaiting {
        private(set) var asked: [AppRef] = []
        private let arrive: @Sendable (AppRef) async -> Bool
        init(_ arrive: @escaping @Sendable (AppRef) async -> Bool) { self.arrive = arrive }
        func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
            asked.append(app)
            return await arrive(app)
        }
    }

    /// "Abre o ventania", a pause, "e coloca ele na direita": another application may be in front by then.
    @Test("Said after its opening ran, \"ele\" is what was opened, and nothing moves until that is in front",
          arguments: [true, false], ["comes", "never comes", "is there"].flatMap { [($0, ""), ($0, "Lumora"), ($0, "lumora")] })
    func saidAfterTheOpening(_ inOneSession: Bool, _ scene: (opened: String, another: String)) async throws {
        // In small letters it is read only by who knows that application is open: the wait does not hang on that.
        let (opened, another) = scene, andAnother = !another.isEmpty
        let observer = FakeObserver(snapshot: Self.screen()), menu = Menu(.pressed), generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        // Keep `frontNow()` aligned with the snapshot so a stale `verifyBehind` read cannot pass `isStillInFront`.
        let show: @Sendable (AppRef) async -> Void = { app in
            let screen = Self.screen(front: app)
            await observer.setSnapshot(screen)
            await observer.answerFront(ObservationUpdate(snapshot: screen, metadata: ObservationMetadata(focusedApp: app)))
        }
        await show(Self.front)
        let coming = Coming { app in
            if opened != "never comes" { await show(app) }
            return opened != "never comes"
        }
        let executor = FakeStepExecutor { step in
            ActionExecutionResult(step: step, outcome: .success, duration: .zero,
                                  openedApplication: step.action == .openApplication(name: "Ventaniax") ? Self.windy
                                      : step.action == .openApplication(name: "Lumora") ? Self.front : nil, effectApplied: true)
        }
        var engine = Self.engine(Self.pieces, front: Self.front, generator: generator, on: .mac)
        engine.menuCommand = menu
        let router = InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in })
        func session() -> SessionCoordinator {
            SessionCoordinator(
                dependencies: .init(router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: FakeOverlay(),
                                    journal: ActionJournal(), eventBus: EventBus(), frontWaiter: coming),
                applicationResolver: Self.pieces, system: .mac)
        }
        let first = session(), second = inOneSession ? first : session()
        var beginning = RoutingFixtures.transcript("abre o ventania")
        (beginning.origin, beginning.providerID) = (.shortcut, LiveSpeechCoordinator.clauseProviderID)
        await first.runTurn(transcript: beginning)
        if !inOneSession { await second.goesOn(with: first.lastTurnDid) }
        // Wait for `verifyBehind` to capture the old front window before moving focus, so the stale-read path is always exercised.
        if inOneSession, opened == "is there" {
            #expect(await waitUntil { await observer.reobserveActions == [.openApplication(name: "Ventaniax")] })
        }
        await show(opened == "is there" ? Self.windy : Self.front)
        // The second one is of the application that is in front meanwhile.
        var rest = RoutingFixtures.transcript("e coloca ele na direita" + (andAnother ? " e o \(another) na esquerda" : ""))
        (rest.origin, rest.providerID, rest.startedAt) = (.shortcut, "final-call", beginning.startedAt.addingTimeInterval(-1))
        await second.runTurn(transcript: rest)

        let open = Action.openApplication(name: "Ventaniax"), place = try Action.press(#require(WindowPlace.right.keys(on: .mac)))
        let done = await executor.executedSteps.map { $0.action }
        let other = andAnother && opened != "never comes"
        let left = try Action.press(#require(WindowPlace.left.keys(on: .mac)))
        #expect(done == [open] + (opened == "comes" ? [place] : []) + (other ? [.openApplication(name: "Lumora"), left] : []))
        #expect(await coming.asked == (opened == "is there" ? [] : [Self.windy]) + (other ? [Self.front] : []))
        // The menu is of the application it was said of, or of none.
        let pressed = await menu.asked.map { $0.app.bundleID }
        #expect(pressed == (opened == "is there" ? [Self.windy.bundleID] : []))
        #expect(generator.recordedRequests().isEmpty)
        for coordinator in [first, second] { await coordinator.stop() }
    }

    @Test("What is left after an opening is read again before any model", arguments: [
        ("abre o ventania. coloca ele na direita", right), ("Abre o ventania e aí coloca ele na direita.", right),
        ("abre o ventania e agora coloca a janela na esquerda", left), ("abre o ventan e então arrasta para a direita", right),
    ])
    func theRestAfterAnOpening(_ request: String, _ placed: String) async throws {
        for system in HostSystem.allCases {
            let routed = try await route(request, menu: nil, on: system, installed: Self.pieces)
            guard case let .steps(steps, _, route) = routed.decision else { Issue.record("not local on \(system)"); continue }
            #expect(route == .local && steps.allSatisfy { $0.origin == .fastPath } && routed.modelCalls == 0)
            #expect(steps.compactMap { try? $0.action.line(on: system) } == ["open \"Ventaniax\"", system == .windows ? Self.onWindows(placed) : placed])
        }
    }

    @Test("What is left and asks for more than the place of the window is for the model", arguments: [
        "abre o ventania e aí coloca ele na direita do texto", "abre o ventania e aí coloca o título na direita",
    ])
    func theRestForTheModel(_ request: String) async throws {
        guard case let .planned(stream, _) = try await route(request, menu: nil, installed: Self.pieces).decision else { Issue.record("placed"); return }
        var told: [PlannedStep] = []
        for try await step in stream { told.append(step) }
        #expect(told.count == 1)
    }

    @Test("The window in front is placed by its menu, and what is left are steps", arguments: [
        ("põe essa janela na esquerda", []), ("put Lumora on the left and Letters on the right", ["open \"Cartas\"", right]),
    ])
    func placesTheFrontWindow(_ request: String, _ left: [String]) async throws {
        let menu = Menu(.pressed)
        guard case let .steps(steps, metrics, _) = try await route(request, menu: menu).decision else { Issue.record("not local"); return }
        #expect(steps.compactMap { try? $0.action.line } == left && metrics.pressedMenuItem)
        let asked = await menu.asked
        #expect(asked.count == 1 && asked[0].app == Self.front && asked[0].titles == WindowPlace.left.itemTitles)
    }

    /// The request leaves no step. Taken for one whose application did not come, all of the sentence would be asked again at its end (`WakeController`), and
    /// the window placed twice.
    @Test("A turn whose window was placed on the way had its application there", arguments: [
        ("abre o Lumora na direita", MenuCommandOutcome.pressed, true), ("open Lumora in the top left corner", .pressed, true),
        ("abre o Lumora na direita", .notPressed, false), ("põe a janela em tela cheia", .pressed, false),
    ])
    func wasThere(_ request: String, _ outcome: MenuCommandOutcome, isThere: Bool) async {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: FakeGeneratorProvider(events: [.textDelta("done\n")]))
        (engine.citedApplications, engine.menuCommand) = (Self.finder, Menu(outcome))
        let executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: .init(router: InvokedRouter(engine: engine, agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }), gate: FakeStepGate(), executor: executor,
                                observer: FakeObserver(snapshot: Self.screen()), voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: Self.installed, system: .mac)
        var transcript = RoutingFixtures.transcript(request)
        transcript.origin = .typed
        await coordinator.runTurn(transcript: transcript)
        #expect(await executor.executedSteps.isEmpty)
        #expect(await coordinator.lastTurnDid.hasOpened == isThere)
        // Nobody kept where the window was: it is not told as undone.
        if isThere { #expect(await !coordinator.lastTurnDid.takeBack()) }
        await coordinator.stop()
    }

    /// What types or presses any other key in it still waits for the focus (`ActionExecutor.awaitWindow`).
    @Test("An application opened to have its window placed is waited for only until the window is there", arguments: [
        (right, HostSystem.mac, true), (named(.topLeft), .mac, true), (right, .windows, false), ("press Cmd+T", .mac, false), ("type \"oi\"", .mac, false), (nil, .mac, false),
    ] as [(String?, HostSystem, Bool)])
    func opensForItsWindow(_ next: String?, _ system: HostSystem, isForItsWindow: Bool) async throws {
        let lines = ["open \"Cartas\""] + (next.map { [$0] } ?? [])
        let steps = try lines.map { ActionStep(id: UUID(), action: try #require(Action(line: system == .mac ? $0 : Self.onWindows($0), on: system)), origin: .fastPath) }
        let executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: .init(router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps, spokenReply: nil) }), gate: FakeStepGate(), executor: executor,
                                observer: FakeObserver(snapshot: Self.screen()), voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: Self.installed, system: system)
        await coordinator.runTurn(transcript: RoutingFixtures.transcript("abre o Cartas"))
        #expect(await executor.executedSteps.first?.isForItsWindow == isForItsWindow)
        await coordinator.stop()
    }

    /// Said on, the sentence may take back what ran at a pause in it (`WaysBack`).
    @Test("A window goes back with an application that the same request started, and not with one that was open already", arguments: [true, false])
    func takenBack(isStarted: Bool) async throws {
        let applications = FakeApplicationController(runningApplications: [Self.front]), executor = FakeStepExecutor(), context = StepGateContext()
        let steps = [Action.openApplication(name: "Lumora"), .press(try #require(WindowPlace.right.keys(on: .mac)))].map { WaysBack.Step(action: $0, context: context) }
        let ways = WaysBack(steps: steps, opening: .init(app: Self.front, launchedSince: isStarted ? Date() : nil))
        let isBack = await ways.takeBack(with: .init(
            router: InvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: FakeGeneratorProvider(events: [])), agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
            gate: FakeStepGate(), executor: executor, observer: FakeObserver(snapshot: Self.screen()), voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
            applications: applications))
        #expect(isBack == isStarted)
        #expect(await executor.forgottenWindows == 1, "no window is moved behind it any more")
    }

    @Test("leaving the opened app does not reactivate the previous one", arguments: [false, true])
    func doesNotReactivateAfterLeavingOpenedApp(isStarted: Bool) async {
        let previous = AppRef(bundleID: "com.example.previous", name: "Previous", pid: 6)
        let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 8)
        let applications = FakeApplicationController(runningApplications: [previous, Self.front, mail])
        let ways = WaysBack(opening: .init(app: Self.front, launchedSince: isStarted ? Date() : nil, frontBefore: previous))
        let isBack = await ways.takeBack(with: .init(
            router: InvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: FakeGeneratorProvider(events: [])), agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
            gate: FakeStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(snapshot: AccessibilitySnapshot(app: mail, windowTitle: "", elements: [], capturedAt: Date())),
            voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), applications: applications))
        #expect(isBack)
        #expect(applications.recordedActivatedApplications().isEmpty)
        #expect(applications.recordedQuitApplications() == (isStarted ? [Self.front] : []))
    }

    @Test("closing the opened app in front does not reactivate the previous one", arguments: [false, true])
    func closesWithoutReactivating(isStarted: Bool) async {
        let previous = AppRef(bundleID: "com.example.previous", name: "Previous", pid: 6)
        let applications = FakeApplicationController(runningApplications: [previous, Self.front])
        let ways = WaysBack(opening: .init(app: Self.front, launchedSince: isStarted ? Date() : nil, frontBefore: previous))
        let isBack = await ways.takeBack(with: .init(
            router: InvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: FakeGeneratorProvider(events: [])), agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
            gate: FakeStepGate(), executor: FakeStepExecutor(), observer: FakeObserver(snapshot: AccessibilitySnapshot(app: Self.front, windowTitle: "", elements: [], capturedAt: Date())),
            voice: FakeVoiceIO(), overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), applications: applications))
        #expect(isBack)
        #expect(applications.recordedActivatedApplications() == [previous])
        #expect(applications.recordedQuitApplications() == (isStarted ? [Self.front] : []))
    }

    /// (the menu's answer, whether the window goes by itself, whether that comes first) and what is tried, in order, each once.
    @Test("The faster way comes first where it is as good, and the other one is left for when it fails", arguments: [
        (MenuCommandOutcome.pressed, true, true, 1, 0, true), (.pressed, false, true, 1, 1, true), (.notPressed, false, true, 1, 1, false),
        (.pressed, true, false, 0, 1, true), (.notPressed, true, false, 1, 1, true), (.notPressed, false, false, 1, 1, false),
    ])
    func whichWayFirst(_ outcome: MenuCommandOutcome, moves: Bool, isFirst: Bool, moved: Int, asked: Int, isThere: Bool) async throws {
        let menu = Menu(outcome, moves: moves, isFirst: isFirst)
        #expect(try await WindowPlace.topRight.place(Self.front, by: menu) == isThere)
        #expect(await menu.moved == Array(repeating: .topRight, count: moved))
        #expect(await menu.asked.count == asked)
    }

    @Test("On Windows the window is placed by itself, and no menu is asked for it", arguments: [MenuCommandOutcome.pressed, .notPressed])
    func noMenuPlacesItOnWindows(_ outcome: MenuCommandOutcome) async throws {
        let menu = Menu(outcome)
        guard case let .steps(steps, _, _) = try await route("põe essa janela na esquerda", menu: menu, on: .windows).decision else { Issue.record("not local"); return }
        #expect(steps.compactMap { try? $0.action.line(on: .windows) } == [Self.onWindows(Self.left)])
        #expect(await menu.asked.isEmpty)
    }

    @Test("The window in front fills the screen by the item that only goes in", arguments: ["põe a janela em tela cheia", "maximiza a janela", "make this window full screen"])
    func fillsTheScreenByItsMenu(_ request: String) async throws {
        let menu = Menu(.pressed)
        let routed = try await route(request, menu: menu)
        guard case let .steps(steps, metrics, _) = routed.decision else { Issue.record("not local"); return }
        #expect(steps.isEmpty && metrics.pressedMenuItem && routed.modelCalls == 0)
        let asked = await menu.asked
        #expect(asked.count == 1 && asked[0].app == Self.front && asked[0].titles == ScreenIntentResolver.fullScreenMenuTitles(enter: true))
    }

    /// The key would take it out on the Mac; on Windows the window is maximized by its own command.
    @Test("A window that already fills the screen has no such item, and no key is sent", arguments: [
        ("põe a janela em tela cheia", HostSystem.mac), ("make this window full screen", .mac),
        ("põe a janela em tela cheia", .windows), ("make this window full screen", .windows),
    ])
    func alreadyFillsTheScreen(_ request: String, _ system: HostSystem) async throws {
        let menu = Menu(.notPressed)
        let routed = try await route(request, menu: menu, on: system)
        if system == .mac {
            #expect(await menu.asked.count == 1, "the item is there, but already filled: no key is sent")
            if case let .steps(steps, _, .local) = routed.decision { Issue.record("done with \(steps)") }
        } else { #expect(await menu.asked.isEmpty) }
    }

    @Test("Neither a question nor Windows asks for that item", arguments: [("põe a janela em tela cheia?", HostSystem.mac), ("põe a janela em tela cheia", .windows)])
    func noItemForTheFullScreen(_ request: String, _ system: HostSystem) async throws {
        let menu = Menu(.pressed)
        _ = try await route(request, menu: menu, on: system)
        #expect(await menu.asked.isEmpty)
    }

    @Test("Where macOS has no such command the person is told so, and nothing else is tried")
    func tellsItCannot() async throws {
        let routed = try await route("põe o Lumora na esquerda e o Cartas na direita", menu: Menu(.notPressed))
        guard case let .planned(stream, _) = routed.decision else { Issue.record("not told"); return }
        var told: [PlannedStep] = []
        for try await step in stream { told.append(step) }
        #expect(told == [.control(.answer(PlannerAnswer(text: SpokenMessages.windowNotPlaced(.left, on: .mac), readsScreen: false, byTheApp: true)))] && routed.modelCalls == 0)
        #expect(SpokenMessages.windowNotPlaced(.right, preferredLanguages: ["pt-BR"], on: .mac) == "Não deu pra pôr a janela na direita.")
        #expect(SpokenMessages.windowNotPlaced(.bottomLeft, preferredLanguages: ["pt-BR"], on: .mac) == "Não deu pra pôr a janela no canto inferior esquerdo.")
        #expect(SpokenMessages.windowNotPlaced(.left, preferredLanguages: ["en-US"], on: .mac) == "I couldn't put the window on the left.")
    }

    @Test("On Linux a window that fitted and ran out of time is not one that refused", arguments: [
        (WindowPlacementFailure.timedOut, "pt-BR", "Não deu pra pôr a janela na esquerda: não deu tempo."),
        (WindowPlacementFailure.timedOut, "en-US", "I couldn't put the window on the left: there was not enough time."),
        (WindowPlacementFailure.refused, "pt-BR", "Não deu pra pôr a janela na esquerda: este programa não deixa."),
        (WindowPlacementFailure.refused, "en-US", "I couldn't put the window on the left: this program doesn't allow it."),
        (nil as WindowPlacementFailure?, "pt-BR", "Não deu pra pôr a janela na esquerda: este programa não deixa."),
        (WindowPlacementFailure.taken, "pt-BR", "Não deu pra pôr a janela na esquerda: este programa não deixa."),
    ])
    func tellsWhyItDidNotGo(_ failure: WindowPlacementFailure?, _ language: String, _ said: String) async throws {
        #expect(SpokenMessages.windowNotPlaced(.left, failure: failure, preferredLanguages: [language], on: .linux) == said)
        // The router says it as it happened, in the language of the system. One that the person took is left to them, and that is what is said.
        let routed = try await route("põe essa janela na esquerda", menu: Menu(.notPressed, failure: failure), on: .linux)
        guard case let .planned(stream, _) = routed.decision else { Issue.record("not told"); return }
        var told: [PlannedStep] = []
        for try await step in stream { told.append(step) }
        let expected = failure == .taken ? SpokenMessages.windowLeft() : SpokenMessages.windowNotPlaced(.left, failure: failure, on: .linux)
        #expect(told == [.control(.answer(PlannerAnswer(text: expected, readsScreen: false, byTheApp: true)))])
    }

    @Test("On Linux a window the person took is not a step that failed: it is left to them")
    func takenOnLinux() async throws {
        let line = try Action.press(#require(WindowPlace.left.keys(on: .linux))).line(on: .linux)
        let pressed = try await press(line, menu: Menu(.notPressed, failure: .taken), on: .linux)
        #expect(pressed.outcome == .failed(reason: ActionExecutor.windowTakenReason) && pressed.keys.isEmpty)
    }

    @Test("The gate lets the keys run, also with nobody knowing what has the focus: the system takes them before any application", arguments: [left, right] + WindowPlace.allCases.dropFirst(2).map(named), HostSystem.allCases)
    func gate(_ line: String, _ system: HostSystem) throws {
        let action = try #require(Action(line: system == .windows ? Self.onWindows(line) : line, on: system))
        func verdict(_ origin: ActionOrigin, focused: Bool) -> SafetyVerdictKind {
            let step = ActionStep(id: UUID(), action: action, origin: origin)
            var target = TargetContext(app: Self.front, element: Self.screen(focused: focused).elements.first)
            target.system = system
            let context = SafetyContext(target: target, now: Date(timeIntervalSince1970: 0))
            return SafetyGate().evaluate(step: step, context: context, taint: .clean, asksBefore: Set(ConfirmationCategory.allCases),
                                         requestText: "põe o Lumora na esquerda").verdict
        }
        for focused in [true, false] { #expect(verdict(.fastPath, focused: focused) == .allow && verdict(.planner, focused: focused) == .allow) }
    }

    // MARK: "Agora fecha ele"

    private static let shell = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 21)
    private static let files = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 22)
    /// The programs as the app is put together: the system tells which ones are running.
    private static let machine = DefaultBrowserApplicationResolver(
        base: InstalledAppsCatalog(initialApps: [app("Terminal", "com.apple.Terminal"), app("Finder", "com.apple.finder"), app("Lumora", "com.example.lumora")]),
        defaultBrowser: { nil }, isRunning: { _ in true })

    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
        func isInACall() async -> Bool? { false }
    }

    /// Requests said one after the other with no shortcut, each in a session of its own, before the real gate with every confirmation line off.
    private func converse(_ said: [(words: String, front: AppRef)], under element: ScreenElement? = nil, asks: Set<ConfirmationCategory> = []) async
        -> (pressed: [String], questions: Int, models: Int) {
        let observer = FakeObserver(snapshot: Self.read(Self.shell)), recent = RecentRequest(), overlay = LoopFakeOverlay(confirmationBehavior: .approve(delay: .zero))
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n")])
        let executor = FakeStepExecutor { step in
            var opened: AppRef?
            if case let .openApplication(name) = step.action { opened = [Self.shell, Self.files].first { $0.name == name } }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, openedApplication: opened, effectApplied: true)
        }
        for request in said {
            var screen = Self.read(request.front)
            if let element, request.words == said.last?.words { screen.elements.append(element) }
            await observer.setSnapshot(screen)
            let coordinator = SessionCoordinator(
                dependencies: .init(
                    router: InvokedRouter(engine: Self.engine(Self.machine, front: request.front, generator: generator), agent: AgentProcessIdentity(),
                                          isOfOnePress: false, log: { _ in }),
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(ConfirmationPreferences(asksBefore: asks)), system: .mac),
                    executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    mediaPlayback: SilentMac(), recentRequest: recent),
                applicationResolver: Self.machine, system: .mac)
            var transcript = RoutingFixtures.transcript(request.words)
            (transcript.origin, transcript.soundWhileSaid) = (.wakePhrase, false)
            await coordinator.runTurn(transcript: transcript)
            await coordinator.stop()
        }
        let pressed = await executor.executedSteps.compactMap { if case .press = $0.action { try? $0.action.line(on: .mac) } else { nil } }
        return (pressed, await overlay.confirmationRequests.count, generator.recordedRequests().count)
    }

    private static func read(_ front: AppRef) -> AccessibilitySnapshot {
        let area = ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", frame: Rect(x: 0, y: 40, width: 600, height: 400),
                                 isFocused: true, app: front)
        return AccessibilitySnapshot(app: front, windowTitle: "projeto", elements: [area], capturedAt: Date(), truncated: false, focusedElement: area.id)
    }

    private static func engine(_ installed: any FastPathApplicationResolving, front: AppRef, generator: FakeGeneratorProvider) -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: installed, system: .mac), generator: generator,
                                      plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration()))
        engine.citedApplications = CitedApplicationFinder(applications: installed, openBundleIDs: { Set([front.bundleID].compactMap { $0 }) })
        return engine
    }

    private static let quit = "press cmd+q"

    @Test("\"Fecha ele\" is the program the request before placed, quit with no model and no question", arguments: [
        "Agora fecha ele.", "Fecha ele.", "fecha ela agora", "pode fechar ele", "encerra ele", "e fecha ele, por favor", "close it", "Now close it.", "quit it",
    ])
    func closesWhatWasPlaced(_ request: String) async {
        let said = await converse([("Arrasta ele para a esquerda.", Self.shell), (request, Self.shell)])
        #expect(said.pressed == [Self.left, Self.quit] && said.questions == 0 && said.models == 0, "\(said)")
    }

    @Test("Also what the request before opened, and the file manager only has its window closed")
    func closesWhatWasOpened() async {
        let terminal = await converse([("Abre o Terminal na direita.", Self.shell), ("agora fecha ele", Self.shell)])
        #expect(terminal.pressed == [Self.right, Self.quit] && terminal.questions == 0 && terminal.models == 0, "\(terminal)")
        let finder = await converse([("Abre o Finder na esquerda.", Self.files), ("fecha ele", Self.files)])
        #expect(finder.pressed == [Self.left, "press cmd+w"] && finder.questions == 0 && finder.models == 0, "\(finder)")
    }

    @Test("Anything else is not quit by \"ele\"", arguments: [
        "não fecha ele", "fecha ele não", "ele fecha às dez", "fecha isso", "fecha", "\"fecha ele\"", "fecha ele e o Lumora",
    ])
    func notAClose(_ request: String) async {
        let said = await converse([("Arrasta ele para a esquerda.", Self.shell), (request, Self.shell)])
        #expect(!said.pressed.contains(Self.quit), "\(said)")
    }

    @Test("\"Ele\" is nothing with no request before, another program in front, a dialog over it, or a request in between")
    func noProgramToQuit() async {
        let alone = await converse([("fecha ele", Self.shell)])
        #expect(!alone.pressed.contains(Self.quit), "\(alone)")
        let other = await converse([("Arrasta ele para a esquerda.", Self.shell), ("fecha ele", Self.front)])
        #expect(!other.pressed.contains(Self.quit), "\(other)")
        let sheet = ScreenElement(id: ElementID(rawValue: "s1"), role: .group, rawRole: "AXSheet", label: "Aviso", app: Self.shell)
        let covered = await converse([("Arrasta ele para a esquerda.", Self.shell), ("fecha ele", Self.shell)], under: sheet)
        #expect(!covered.pressed.contains(Self.quit), "\(covered)")
        let between = await converse([("Arrasta ele para a esquerda.", Self.shell), ("que horas são", Self.shell), ("fecha ele", Self.shell)])
        #expect(!between.pressed.contains(Self.quit), "\(between)")
    }

    @Test("With the line about closing on, it is still asked")
    func keepsAskingWithTheLineOn() async {
        let said = await converse([("Arrasta ele para a esquerda.", Self.shell), ("Agora fecha ele.", Self.shell)], asks: [.closeOrQuit])
        #expect(said.questions == 1 && said.models == 0, "\(said)")
    }

    @Test("A dictated Enter is pressed with no model, also in a terminal", arguments: ["Aperta Enter.", "dá enter", "dá um enter", "press enter", "aperta o enter"])
    func dictatedEnter(_ request: String) async {
        let said = await converse([(request, Self.shell)])
        #expect(said.pressed == ["press return"] && said.models == 0, "\(said)")
    }

    // MARK: The menu

    private actor Menu: MenuCommandPressing {
        let outcome: MenuCommandOutcome
        /// Whether the window goes there when it is moved by itself; nil when the person took it on its way.
        let moves: Bool?
        /// Why the last placement failed, when the system can tell.
        let failure: WindowPlacementFailure?
        /// Whether it stopped there by the item: nil when nobody can tell.
        let rests: Bool?
        let isAsked: Bool
        /// Whether that is tried before the menu.
        let isFirst: Bool
        /// Whether the application has just opened.
        let keeps: Bool
        private(set) var kept: [Bool] = []
        private(set) var asked: [(titles: [String], submenus: [String], app: AppRef)] = []
        let refusal: ScreenOutOfReach?
        private(set) var moved: [WindowPlace] = [], watched: [WindowPlace] = [], forgotten = 0
        /// Nil: the platform cannot tell. Asked before placing a window directly (`hasWindow`).
        var hasWindow: Bool?
        init(_ outcome: MenuCommandOutcome, failure: WindowPlacementFailure? = nil, moves: Bool? = false, rests: Bool? = true, isAsked: Bool = false,
             isFirst: Bool = false, keeps: Bool = false, refusal: ScreenOutOfReach? = nil, hasWindow: Bool? = nil) {
            (self.outcome, self.failure, self.moves, self.rests, self.isAsked, self.isFirst, self.keeps) = (outcome, failure, moves, rests, isAsked, isFirst, keeps)
            self.refusal = refusal
            self.hasWindow = hasWindow
        }

        func mayPlaceWindow(of app: AppRef) async -> Bool { !isAsked }
        func watchWindow(of app: AppRef, goingTo place: WindowPlace) async { watched.append(place) }
        func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? { rests }
        func forgetWindows() async { forgotten += 1 }
        func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool {
            kept.append(isThere)
            return keeps
        }
        func movesWindowsFirst(of app: AppRef) async -> Bool { isFirst }
        func hasWindow(of app: AppRef) async -> Bool? { hasWindow }
        func lastPlacementFailure() async -> WindowPlacementFailure? { failure }

        func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? {
            moved.append(place)
            return moves
        }

        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome {
            asked.append((titles, [], app))
            if let refusal { throw refusal }
            return outcome
        }
        func pressMenuItem(titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome {
            asked.append((titles, submenus, app))
            if let refusal { throw refusal }
            return outcome
        }
    }

    private func press(
        _ line: String, menu: Menu?, in app: AppRef = front, applications: FakeApplicationController? = nil, on system: HostSystem = .mac
    ) async throws -> (outcome: ActionOutcome, keys: [InputPrimitive], outOfReach: ScreenOutOfReach?) {
        let input = FakeInputDriver(), applications = applications ?? FakeApplicationController(runningApplications: [app])
        let executor = ActionExecutor(input: input, applications: applications,
                                      accessibility: FakeAccessibilityReader(snapshots: [Self.screen()], frontmost: app),
                                      clock: RecordingClock(), menuCommand: menu, style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) },
                                      system: system)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line, on: system)), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1))
        let result = await executor.executeStep(step, approvedTarget: nil, approvedDropTarget: nil, approvedApplication: app)
        return (result.outcome, input.recordedPrimitives(), result.outOfReach)
    }

    @Test("The item of the Window menu is pressed, and never the keys: those may change desktops")
    func pressesTheMenuItem() async throws {
        let menu = Menu(.pressed)
        let pressed = try await press(Self.left, menu: menu)
        #expect(pressed.outcome == .success && pressed.keys.isEmpty)
        let asked = await menu.asked
        #expect(asked.count == 1 && asked[0].app == Self.front)
        #expect(asked[0].titles.contains("Left") && asked[0].titles.contains("Esquerda") && !asked[0].titles.contains("Right"))
        #expect(asked[0].submenus == WindowPlace.menuTitles)
        #expect(try await press(Self.hide, menu: menu).keys == [.press(KeyCombo(key: "h", modifiers: [.command]))], "any other shortcut goes as it was")
        #expect(try await press(Self.right, menu: Menu(.unconfirmed)).outcome == .success, "it may have happened")
    }

    @Test("A menu that refuses for the screen ends the routing with that reason, not with a key or a missing item",
          arguments: ["põe essa janela na esquerda", "põe a janela em tela cheia"], ScreenOutOfReach.allCases)
    func theRoutingKeepsTheRefusal(_ request: String, _ reason: ScreenOutOfReach) async {
        await #expect(throws: reason) { _ = try await route(request, menu: Menu(.pressed, refusal: reason)) }
    }

    @Test("A step refused for the screen keeps the reason", arguments: ScreenOutOfReach.allCases)
    func theStepKeepsTheRefusal(_ reason: ScreenOutOfReach) async throws {
        let pressed = try await press(Self.left, menu: Menu(.pressed, refusal: reason))
        #expect(pressed.outOfReach == reason && pressed.keys.isEmpty)
    }

    @Test("Without the item the window itself is moved, once, and after an item was pressed only when it did not get there", arguments: WindowPlace.allCases)
    func movesTheWindow(_ place: WindowPlace) async throws {
        let line = try Action.press(#require(place.keys(on: .mac))).line(on: .mac)
        let menu = Menu(.notPressed, moves: true), pressed = try await press(line, menu: menu)
        #expect(pressed.outcome == .success && pressed.keys.isEmpty)
        #expect(await menu.moved == [place])
        #expect(await menu.asked.map(\.titles) == [place.itemTitles])
        for outcome in [MenuCommandOutcome.pressed, .unconfirmed] {
            for (rests, moves) in [(true, false), (nil, false), (false, true), (false, false)] as [(Bool?, Bool)] {
                let menu = Menu(outcome, moves: moves, rests: rests)
                #expect(try await press(line, menu: menu).outcome == .success, "whoever asks next does not wait for the window to stop")
                #expect(await menu.watched == [place])
                #expect(await place.check(Self.front, by: menu) == (rests == false ? moves : rests), "nobody can tell is not to be there")
                #expect(await menu.moved == (rests == false ? [place] : []))
            }
        }
        // The window in front, with no step at all.
        let direct = Menu(.notPressed, moves: true)
        guard case let .steps(steps, _, _) = try await route("põe o Lumora \(place.said(english: false))", menu: direct).decision else { Issue.record("not local"); return }
        #expect(steps.isEmpty)
        #expect(await direct.moved == [place])
    }

    @Test("A window placed with its application just opened is still looked at, and one that did not show yet is waited for", arguments: [
        (true, true, true), (true, true, false), (true, false, true), (true, false, false), (false, true, true), (false, false, true), (false, false, false),
    ])
    func justOpened(isFirst: Bool, moves: Bool, keeps: Bool) async throws {
        let menu = Menu(.notPressed, moves: moves, isFirst: isFirst, keeps: keeps)
        let isDone = try await press(Self.left, menu: menu).outcome == .success
        #expect(isDone == (moves || keeps))
        #expect(await menu.kept == [moves])
        #expect(await menu.moved == [.left])
        // The item was pressed: `watchWindow` looks at all of it.
        let pressed = Menu(.pressed, keeps: keeps)
        #expect(try await press(Self.left, menu: pressed).outcome == .success)
        #expect(await pressed.kept.isEmpty)
        #expect(await pressed.watched == [.left])
    }

    @Test("What may close, hide or minimize a window ends the look at the ones on their way; opening and writing do not", arguments: [
        ("press cmd+h", 1), ("press cmd+m", 1), ("press cmd+w", 1), ("open \"Lumora\"", 0), ("press ctrl+fn+left", 0), ("wait 10", 0),
    ])
    func endsTheLook(_ line: String, times: Int) async throws {
        let menu = Menu(.pressed)
        _ = try await press(line, menu: menu)
        #expect(await menu.forgotten == times)
    }

    /// Whether the window may still be moved by itself is for `moveWindow` to say: false here, as with a password asked for.
    @Test("With a question of the system in front no menu is pressed, and when the window does not move the person is told that it is theirs", arguments: [false, true])
    func noMenuBehindAQuestion(isFirst: Bool) async throws {
        let menu = Menu(.pressed, isAsked: true, isFirst: isFirst)
        let refused = try await press(Self.right, menu: menu)
        #expect(refused.outOfReach == .systemWindow && refused.outcome != .success)
        guard case let .planned(stream, _) = try await route("põe essa janela na direita", menu: menu).decision else { Issue.record("not told"); return }
        var told: [PlannedStep] = []
        for try await step in stream { told.append(step) }
        #expect(told == [.control(.answer(PlannerAnswer(text: ScreenOutOfReach.systemWindow.message(), readsScreen: false, byTheApp: true)))])
        // With none in front, what is told is that it did not go there.
        #expect(try await press(Self.right, menu: Menu(.notPressed, isFirst: isFirst)).outOfReach == nil)
        #expect(await menu.asked.isEmpty)
        #expect(await menu.moved == (isFirst ? [.right, .right] : []))
        #expect(await menu.watched.isEmpty)
    }

    @Test("A question of the system left open somewhere does not keep a window from being moved by itself")
    func movesWithAQuestionOpen() async throws {
        let menu = Menu(.pressed, moves: true, isAsked: true, isFirst: true)
        #expect(try await press(Self.right, menu: menu).outcome == .success)
        guard case let .steps(steps, _, _) = try await route("põe essa janela na direita", menu: menu).decision else { Issue.record("not done"); return }
        #expect(steps.isEmpty)
        #expect(await menu.moved == [.right, .right])
        #expect(await menu.asked.isEmpty)
    }

    @Test("A window that the person took on its way is theirs: no menu, no other try, and it is not told as done", arguments: [false, true])
    func takenByThePerson(isFirst: Bool) async throws {
        let menu = Menu(.notPressed, moves: nil, isFirst: isFirst, keeps: true)
        #expect(try await press(Self.left, menu: menu).outcome == .failed(reason: ActionExecutor.windowTakenReason))
        #expect(await menu.moved == [.left])
        #expect(await menu.asked.count == (isFirst ? 0 : 1))
        #expect(await menu.kept.isEmpty)
        #expect(await WindowPlace.left.check(Self.front, by: Menu(.pressed, moves: nil, rests: false)) == nil)
        guard case let .planned(stream, _) = try await route("põe essa janela na esquerda", menu: menu).decision else { Issue.record("told as done"); return }
        var told: [PlannedStep] = []
        for try await step in stream { told.append(step) }
        #expect(told == [.control(.answer(PlannerAnswer(text: SpokenMessages.windowLeft(), readsScreen: false, byTheApp: true)))])
        // What else was asked is still done.
        guard case let .steps(steps, metrics, _) = try await route("put Lumora on the left and Letters on the right", menu: menu).decision else { Issue.record("not local"); return }
        #expect(steps.count == 2 && !metrics.pressedMenuItem)
    }

    @Test("Without the item the step fails with its reason, and no key is sent")
    func noSuchCommand() async throws {
        let pressed = try await press(Self.right, menu: Menu(.notPressed))
        #expect(pressed.keys.isEmpty)
        guard case let .failed(reason) = pressed.outcome else { Issue.record("not a failure"); return }
        #expect(ActionExecutor.windowNotPlaced(reason) == .right)
        #expect(ActionExecutor.windowNotPlaced("No application known to be in front") == nil)
    }

    @Test("On Linux the shell is asked for every place, also of a terminal, and nothing is typed", arguments: WindowPlace.allCases)
    func linuxAsksItsShell(_ place: WindowPlace) async throws {
        let menu = Menu(.pressed), terminal = AppRef(bundleID: "org.gnome.Ptyxis", name: "Terminal", pid: 8)
        let line = try Action.press(#require(place.keys(on: .linux))).line(on: .linux)
        let pressed = try await press(line, menu: menu, in: terminal, on: .linux)
        #expect(pressed.outcome == .success && pressed.keys.isEmpty)
        #expect(await menu.asked.map(\.titles) == [place.itemTitles])
        let routed = try await route("põe o Lumora \(place.said(english: false))", menu: menu, on: .linux)
        guard case let .steps(steps, _, _) = routed.decision else { Issue.record("not local"); return }
        #expect(steps.isEmpty)
        #expect(await menu.asked.count == 2)
    }

    @Test("With nobody to press a menu the keys are sent")
    func keysWithoutAMenu() async throws {
        #expect(try await press(Self.left, menu: nil).keys == [.press(KeyCombo(key: "left", modifiers: [.control, .function]))])
    }

    /// Its question is gone because nothing is written there: so nothing is, whatever happens to the menu.
    @Test("In a terminal the keys never go, with no menu to press and with the item greyed", arguments: [left, right], [false, true])
    func neverTypedInATerminal(_ line: String, _ hasMenu: Bool) async throws {
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 8)
        let pressed = try await press(line, menu: hasMenu ? Menu(.notPressed) : nil, in: terminal)
        #expect(pressed.keys.isEmpty)
        guard case let .failed(reason) = pressed.outcome else { Issue.record("not a failure"); return }
        #expect(ActionExecutor.windowNotPlaced(reason) == (line == Self.left ? .left : .right))
    }

    /// On Linux the shell moves the window by itself, for a terminal as for any other.
    @Test("In a terminal of any system the window goes where something can put it, with no key, and nobody is told that it went when it did not", arguments: [
        (HostSystem.mac, "com.apple.Terminal", "Terminal"), (.windows, "windowsterminal.exe", "Terminal"), (.linux, "org.gnome.Ptyxis", "Ptyxis"),
    ])
    func aTerminalOnEverySystem(_ system: HostSystem, _ id: String, _ name: String) async throws {
        let terminal = AppRef(bundleID: id, name: name, pid: 8)
        try #require(SurfaceClassifier.isShellSurface(app: terminal, on: system))
        for (line, half) in [(Self.left, WindowPlace.left), (Self.right, .right)] {
            for goes in [true, false] {
                let menu = Menu(goes ? .pressed : .notPressed), applications = FakeApplicationController(runningApplications: [terminal])
                if !goes { applications.refuseCommands() }
                let pressed = try await press(system == .windows ? Self.onWindows(line) : line, menu: menu, in: terminal, applications: applications, on: system)
                #expect(pressed.keys.isEmpty)
                #expect(await menu.asked.count == (system == .windows ? 0 : 1))
                if goes {
                    #expect(pressed.outcome == .success)
                } else {
                    guard case let .failed(reason) = pressed.outcome else { Issue.record("not a failure"); return }
                    #expect(ActionExecutor.windowNotPlaced(reason) == half)
                }
            }
        }
    }

    @Test("What no key of Windows does is done to the window, and nothing is typed", arguments: WindowsCommand.allCases.filter(\.isDoneWithoutKeys))
    func withNoKey(_ command: WindowsCommand) async throws {
        let applications = FakeApplicationController(runningApplications: [Self.front]), line = "press \(command.rawValue)"
        let done = try await press(line, menu: nil, applications: applications, on: .windows)
        #expect(done.outcome == .success && done.keys.isEmpty)
        #expect(applications.recordedCommands().map(\.command) == [command] && applications.recordedCommands().map(\.application) == [Self.front])

        applications.refuseCommands()
        let refused = try await press(line, menu: nil, applications: applications, on: .windows)
        guard case let .failed(reason) = refused.outcome else { Issue.record("not a failure"); return }
        #expect(refused.keys.isEmpty && ActionExecutor.windowNotPlaced(reason) == WindowPlace(command))
        // A question of the system came to the front meanwhile: that is what the person is told.
        applications.refuseCommands(.systemWindow)
        #expect(try await press(line, menu: nil, applications: applications, on: .windows).outOfReach == .systemWindow)
    }

    @Test("What goes with the Windows key is typed", arguments: WindowsCommand.allCases.filter { !$0.isDoneWithoutKeys })
    func withTheWindowsKey(_ command: WindowsCommand) async throws {
        let applications = FakeApplicationController(runningApplications: [Self.front])
        #expect(try await press("press \(command.rawValue)", menu: nil, applications: applications, on: .windows).keys == [.press(KeyCombo(command))])
        #expect(applications.recordedCommands().isEmpty)
    }
}
