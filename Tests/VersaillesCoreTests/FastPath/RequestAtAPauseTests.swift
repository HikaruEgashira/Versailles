import Foundation
import Testing
@testable import VersaillesCore

private struct Catalog: FastPathApplicationResolving {
    /// Name, and whether it is open.
    static let apps: [(name: String, isOpen: Bool)] = [
        ("Notas", true), ("Mail", true), ("Terminal", false), ("Calculator", false), ("1Password", false), ("Google Chrome", true), ("Code", true), ("Code Runner", false), ("Calculadora", false),
        ("Calendário", false), ("Calendário na Nuvem", false), ("WhatsApp", false), ("Spotify", false), ("Safari", true),
    ]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0.name, bundleID: "com.example.\($0.name)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? {
        Self.apps.contains { TextNormalizer.normalize($0.name).hasPrefix(TextNormalizer.normalize(name) + " ") }
    }
    func isApplicationRunning(bundleID: String) -> Bool? {
        Self.apps.contains { $0.isOpen && "com.example.\($0.name)" == bundleID }
    }
}

@Suite("A whole request at a short pause")
struct RequestAtAPauseTests {
    private let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()),
                                        applicationNames: { Catalog.apps.map(\.name) }, locale: "pt-BR")

    @Test("what is whole and leaves nothing behind runs", arguments: [
        "abre o Notas", "Abre o Notas.", "abra o Mail", "open Mail", "pausa", "pausa o vídeo", "pause the video",
        "rola pra baixo", "scroll down", "vai pro topo", "tela cheia", "abre a Calculadora",
    ])
    func runs(request: String) { #expect(pause.mayRun(request)) }

    @Test("what may go on, or asks for more, waits", arguments: [
        "abre o", "abre", "escreve que", "abre o Code", "toca", "toca a música", "volta dez", "rola", "desce", "open", "scroll",
        "rola pra baixo e", "scroll down and", "rola pra baixo até o", "scroll down to the",
        "abre o Notas e", "abre o Notas e cria", "abre o Notas não", "não abre o Notas", "não", "", "que horas são",
    ])
    func waitsForMore(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what writes, sends, deletes, closes, buys, answers or creates waits for the end", arguments: [
        "fecha o Notas", "fecha a janela", "fecha a aba", "close the window", "apaga essa linha", "manda um oi pra Ana", "send it",
        "escreve bom dia", "compra esse livro", "sim", "pode", "confirma", "cancela", "para", "nova aba", "cria uma nova nota",
        "curte esse vídeo", "aperta enter", "continua rolando pra baixo", "rola pra baixo até eu falar pare",
    ])
    func waitsForTheEnd(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what would stay open if the person changed their mind waits", arguments: ["abre o youtube.com", "nova janela"])
    func leavesNothingOpen(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what is left of the sentence, once its start ran", arguments: [
        ("Abre o Notas.", "Abre o Notas e fecha o Mail.", RequestAtAPause.Rest.request("e fecha o Mail.", continues: false)),
        ("open Notas", "Open Notas, and close Mail", .request("and close Mail", continues: false)),
        ("abre o Notas", "abra o Notas e fecha o Mail", .request("e fecha o Mail", continues: false)),
        ("rola pra baixo", "rola pra baixo um pouco", .nothing),
        ("pausa", "pausa o vídeo", .nothing),
        ("abre o Notas", "abre o Notas, por favor.", .nothing),
        ("abre o Notas.", "Abre o Notas", .nothing),
    ])
    func rest(done: String, sentence: String, expected: RequestAtAPause.Rest) {
        #expect(pause.rest(of: done, in: sentence) == expected)
    }

    /// Whoever takes it back needs to know which opening, even when nothing else is asked.
    @Test("an opening taken back is told from the opening on", arguments: [
        ("abre o Notas", "Abre o Notas, não, o Mail.", "Abre o Notas, não, o Mail."), ("abre o Notas", "abre o Notas e deixa pra lá", "abre o Notas e deixa pra lá"),
        ("abre o Mail, abre o Notas", "abre o Mail e abre o Notas, não, a Calculadora", "abre o Notas, não, a Calculadora"),
    ])
    func takenBack(done: String, sentence: String, request: String) {
        #expect(pause.rest(of: done, in: sentence) == .request(request, continues: false))
    }

    /// Said without the pause it would have been read whole, and so it is.
    @Test("a change of mind is read with what it changes", arguments: ["não, o Mail", "do trabalho", "em tela cheia"])
    func readWhole(more: String) {
        guard case let .request(text, _) = pause.rest(of: "Abre o Notas.", in: "Abre o Notas \(more)") else {
            Issue.record("nothing left of it")
            return
        }
        #expect(text == "Abre o Notas \(more)")
    }

    @Test("read as something else the second time, no word is lost", arguments: [
        "abre as contas e fecha o Mail", "abre o Mail e fecha a janela", "não abre o Notas", "Versátil, abre o Notas e fecha o Mail",
        "escreve abre o Notas e fecha o Mail",
    ])
    func readOtherwise(sentence: String) {
        guard case let .request(text, _) = pause.rest(of: "abre o Notas", in: sentence) else {
            Issue.record("nothing left of it")
            return
        }
        #expect(text == sentence)
    }

    @Test("a denial is never taken for the word that ran", arguments: [
        ("pausa", "não fecha a janela"), ("pausa o vídeo", "não o vídeo e fecha a janela"), ("pause", "don't close the window"),
    ])
    func aDenial(done: String, sentence: String) {
        #expect(pause.rest(of: done, in: sentence) == .request(sentence, continues: false))
    }

    @Test("nor is another action", arguments: [("pausa o vídeo", "envia o vídeo e fecha o Mail"), ("pause the video", "send the video and close Mail")])
    func anotherAction(done: String, sentence: String) {
        #expect(pause.rest(of: done, in: sentence) == .request(sentence, continues: false))
    }

    @Test("a cough read as less than what ran asks for nothing", arguments: ["abre", "abre o"])
    func less(sentence: String) {
        #expect(pause.rest(of: "abre o Notas", in: sentence) == .nothing)
    }

    @Test("each window goes to its side once, leaving the last order to the final", arguments: [
        ("Abre o Terminal na direita", "depois abre a Calculadora na esquerda", "e faz várias contas"),
        ("Abre o Terminal na direita", "depois a Calculadora na esquerda", "e apaga o arquivo"),
        ("Open my Terminal to the right", "and then open the Calculator app on the left", "and do a bunch of calculations"),
    ])
    func twoWindows(first: String, next: String, rest: String) throws {
        let second = next.split(separator: " ").drop(while: { ["and", "then", "depois"].contains($0) }).joined(separator: " ")
        let both = first + ", " + next, whole = both + " " + rest
        #expect(pause.mayRunAlready(in: first, after: []) == first)
        #expect(pause.mayRunAlready(in: both, after: [first]) == second)
        #expect(pause.mayRunAlready(in: whole, after: [first, second]) == nil)
        #expect(pause.rest(of: first + ", " + second, in: whole) == .request(rest, continues: false))
        #expect(pause.rest(of: first + ", " + second, in: both) == .nothing)
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        let now = Date()
        var speech = Transcript(id: UUID(), text: whole, isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
        let sent = live.atRest(speech)
        #expect(sent.compactMap { if case let .immediate(t) = $0.kind { t.text } else { nil } } == [first, second])
        #expect(live.atRest(speech).isEmpty)
        speech.isFinal = true
        let final = try #require(live.ingest(speech).last)
        guard case let .finalTurn(tail) = final.kind else { Issue.record("missing tail"); return }
        #expect(tail.text == rest)
    }

    /// From 24 recordings: names in lower case, and "and" and "open the" heard as something else.
    @Test("windows as Apple's recognizer writes them", arguments: [
        ("pt-BR", "abre o terminal na direita depois abre a calculadora na esquerda e faz várias contas", ["abre o Terminal na direita", "abre a Calculadora na esquerda"], "e faz várias contas"),
        ("pt-BR", "abre o terminal à direita e depois da calculadora da esquerda e faz várias contas.", ["abre o Terminal à direita", "da Calculadora da esquerda"], "e faz várias contas."),
        ("en-US", "open my terminal to the right, and then open the calculator app on the left end, do a bunch of calculations as rapidly as you can.",
         ["open my Terminal to the right", "open the Calculator app on the left"], "and, do a bunch of calculations as rapidly as you can."),
        ("en-US", "opened the terminal on the right and then the calculator on the left end do some math", ["open the Terminal on the right", "the Calculator on the left"], "and do some math"),
    ])
    func asTheyAreHeard(locale: String, sentence: String, windows: [String], rest: String) {
        let rules = RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) }, locale: locale)
        var done: [String] = []
        while let next = rules.mayRunAlready(in: sentence, after: done), done.count < 4 { done.append(next) }
        #expect(done == windows)
        #expect(rules.rest(of: done.joined(separator: ", "), in: sentence) == .request(rest, continues: false))
    }

    @Test("an app that opened before its side was written is only placed", arguments: [
        ("pt-BR", "abre a Calculadora", " na direita", "põe Calculadora na direita", " e faz várias contas"),
        ("en-US", "Open Calculator", " to the right", "put Calculator on the right", " and do a bunch of calculations"),
    ])
    func theSideComesLater(locale: String, opening: String, side: String, placing: String, rest: String) throws {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        let now = Date()
        var speech = Transcript(id: UUID(), text: opening, isFinal: false, locale: locale, startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
        func orders(_ requests: [LiveSpeechRequest]) -> [String] { requests.compactMap { if case let .immediate(t) = $0.kind { t.text } else { nil } } }
        #expect(orders(live.atRest(speech)).map { $0.lowercased() } == [opening.lowercased()])
        speech.text = opening + side
        #expect(orders(live.atRest(speech)) == [placing])
        speech.text += rest
        #expect(live.atRest(speech).isEmpty)
        speech.isFinal = true
        guard case let .finalTurn(tail)? = live.ingest(speech).last?.kind else { Issue.record("missing tail"); return }
        #expect(tail.text == rest.trimmingCharacters(in: .whitespaces))
    }

    @Test("the final writes the window another way, and it is not placed again", arguments: [
        ("abre Terminal do lado direito e faz várias contas", "e faz várias contas" as String?), ("abre o Terminal na esquerda e faz várias contas", nil),
    ])
    func aWindowRewritten(final: String, rest: String?) throws {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        let now = Date()
        var speech = Transcript(id: UUID(), text: "abre o Terminal na direita", isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
        #expect(live.atRest(speech).count == 1)
        (speech.text, speech.isFinal) = (final, true)
        switch live.ingest(speech).last?.kind {
        case let .finalTurn(tail)?: #expect(tail.text == rest)
        case .corrected?: #expect(rest == nil)
        default: Issue.record("neither the rest nor a correction")
        }
    }

    @Test("a side alone, a denial and words to write never place windows", arguments: [
        "abre o 1Password na direita", "abre o Terminal na direita da planilha", "abre o Terminal na direita e não a Calculadora",
        "escreve abre o Terminal na direita e faz", "open Unknown on the left and do", "open Terminal on the right of the text",
        "open Terminal on the right end of the text", "abre uma janela na direita e escreve", "põe o terminal na direita e escreve",
    ])
    func noWindow(_ text: String) { #expect(pause.mayRunAlready(in: text, after: []) == nil) }

    // MARK: The name is whole, and the place is still to come

    /// The blocks of Apple's recognizer, 0.9 s apart, and what runs at each one.
    private static let blocks: [(locale: String, said: [(text: String, runs: [String])], rest: String)] = [
        ("pt-BR", [("abre o app", []), ("abre o app calculadora na", ["abre o app Calculadora"]),
                   ("abre o app calculadora na esquerda", ["põe Calculadora na esquerda"]), ("abre o app calculadora na esquerda e faz um", [])], "e faz um monte de contas"),
        ("en-US", [("open the calculator", []), ("open the calculator app on the", ["open the Calculator app"]),
                   ("open the calculator app on the left and do", ["put Calculator on the left"])], "and do a bunch of calculations"),
        ("pt-BR", [("abre o meu terminal", []), ("abre o meu terminal na", ["abre Terminal"]), ("abre o meu terminal na direita e", ["põe Terminal na direita"]),
                   ("abre o meu terminal na direita e depois abre o app", []), ("abre o meu terminal na direita e depois abre o app calculadora na", ["abre o app Calculadora"]),
                   ("abre o meu terminal na direita e depois abre o app calculadora na esquerda e", ["põe Calculadora na esquerda"])],
         "e faz um monte de contas o mais rápido que você conseguir"),
        ("en-US", [("open my terminal to the", ["open Terminal"]), ("open my terminal to the right and then the calculator on", ["put Terminal on the right"]),
                   ("open my terminal to the right and then the calculator on the", ["open Calculator"]),
                   ("open my terminal to the right and then the calculator on the left", ["put Calculator on the left"])], "and do some math"),
    ]

    /// Corners go as soon as they are said; "em cima" and "embaixo" wait for the next order or the end, and the application opens meanwhile.
    private static let places: [(locale: String, said: [(text: String, runs: [String])], rest: String?)] = [
        ("pt-BR", [("abre o Terminal no canto", ["abre o Terminal"]), ("abre o Terminal no canto superior", []),
                   ("abre o Terminal no canto superior direito", ["põe Terminal no canto superior direito"])], nil),
        ("en-US", [("open Terminal in the top", ["open Terminal"]), ("open Terminal in the top right", ["put Terminal in the top right corner"])], nil),
        ("pt-BR", [("abre o Terminal em cima", ["abre o Terminal"]), ("abre o Terminal em cima e depois a calculadora embaixo", ["põe Terminal em cima", "abre Calculadora"]),
                   ("abre o Terminal em cima e depois a calculadora embaixo e faz", ["põe Calculadora embaixo"])], "e faz várias contas"),
        ("pt-BR", [("abre o Terminal embaixo", ["abre o Terminal"]), ("abre o Terminal embaixo à", []), ("abre o Terminal embaixo à esquerda", ["põe Terminal no canto inferior esquerdo"])], nil),
        ("en-US", [("open Terminal at the bottom", ["open Terminal"]), ("open Terminal at the bottom and", ["put Terminal at the bottom"])], "and do some math"),
        ("pt-BR", [("abre o Terminal na metade", ["abre o Terminal"]), ("abre o Terminal na metade de baixo", [])], nil),
    ]

    @Test("the eight places are read while they are said", arguments: places.indices)
    func placesWhileSpeaking(index: Int) throws {
        let (locale, said, rest) = Self.places[index]
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        for (text, runs) in said {
            #expect(Self.orders(live.atRest(Self.speech(text, locale))) == runs, "\(text)")
            #expect(live.atRest(Self.speech(text, locale)).isEmpty, "twice: \(text)")
        }
        let last = try #require(said.last).text, end = rest.map { String($0.split(separator: " ", maxSplits: 1)[1]) }
        let requests = live.ingest(Self.speech([last, end].compactMap { $0 }.joined(separator: " ").replacingOccurrences(of: "faz faz", with: "faz"), locale, isFinal: true))
        #expect(Self.orders(requests) == (last.hasSuffix("metade de baixo") ? ["põe Terminal embaixo"] : []))
        switch requests.last?.kind {
        case let .finalTurn(tail)?: #expect(tail.text == rest)
        case .finalHandled?: #expect(rest == nil)
        default: Issue.record("no end")
        }
    }

    @Test("above or below something else is no place on the screen: the sentence goes whole to who sees it", arguments: [
        ("pt-BR", "abre o Terminal em cima", " do Notas"), ("pt-BR", "abre o Terminal embaixo", " do Mail e escreve bom dia"), ("pt-BR", "abre o Terminal no topo", " da lista"),
        ("en-US", "open Terminal at the top", " of the list"), ("en-US", "open Terminal at the bottom", " of Notas"),
    ])
    func aboveSomething(locale: String, start: String, end: String) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        // Opening it is right either way.
        #expect(Self.orders(live.atRest(Self.speech(start, locale))).count == 1)
        #expect(Self.orders(live.atRest(Self.speech(start + end, locale))).isEmpty)
        guard case let .finalTurn(tail)? = live.ingest(Self.speech(start + end, locale, isFinal: true)).last?.kind else { Issue.record("no rest"); return }
        #expect(tail.text == start + end)
    }

    /// "The browser" of the system, with something else in front, and with another browser in front.
    @Test("the browser", arguments: [("com.apple.finder", ["abre o navegador", "põe Google Chrome na direita"]), ("com.apple.Safari", [])])
    func theBrowser(front: String, runs: [String]) {
        let resolver = DefaultBrowserApplicationResolver(
            base: Catalog(), defaultBrowser: { FastPathApplication(displayName: "Google Chrome", bundleID: "com.example.Google Chrome") }, frontBundleID: { front })
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: resolver), applicationNames: { Catalog.apps.map(\.name) })
        #expect(Self.orders(live.atRest(Self.speech("abre o navegador na", "pt-BR"))) == Array(runs.prefix(1)))
        #expect(Self.orders(live.atRest(Self.speech("abre o navegador na direita", "pt-BR"))) == Array(runs.dropFirst()))
        let last = live.ingest(Self.speech("abre o navegador na direita", "pt-BR", isFinal: true)).last
        if runs.isEmpty { #expect(last.map { if case let .finalTurn(all) = $0.kind { all.text == "abre o navegador na direita" } else { false } } == true) }
        else { #expect(last?.kind == .finalHandled) }
    }

    @Test("the default browser is no matter of what is in front", arguments: ["com.apple.finder", "com.apple.Safari"])
    func theDefaultBrowser(front: String) {
        let resolver = DefaultBrowserApplicationResolver(
            base: Catalog(), defaultBrowser: { FastPathApplication(displayName: "Google Chrome", bundleID: "com.example.Google Chrome") }, frontBundleID: { front })
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: resolver), applicationNames: { Catalog.apps.map(\.name) })
        #expect(Self.orders(live.atRest(Self.speech("abre o navegador padrão na", "pt-BR"))) == ["abre o navegador padrão"])
        #expect(Self.orders(live.atRest(Self.speech("abre o navegador padrão na direita", "pt-BR"))) == ["põe Google Chrome na direita"])
    }

    private static func rules(_ locale: String) -> RequestAtAPause {
        RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) }, locale: locale)
    }

    private static func speech(_ text: String, _ locale: String, isFinal: Bool = false) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: locale, startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
    }

    private static func orders(_ requests: [LiveSpeechRequest]) -> [String] { requests.compactMap { if case let .immediate(t) = $0.kind { t.text } else { nil } } }

    @Test("an application opens at its name, and its side only moves it", arguments: blocks.indices)
    func opensAtTheName(index: Int) throws {
        let (locale, said, rest) = Self.blocks[index]
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        // By a recognizer that comes to rest at each block, as Apple's does: "abre a calculadora" alone runs there too, as before.
        for (text, runs) in said where !text.hasSuffix("the calculator") {
            #expect(Self.orders(live.atRest(Self.speech(text, locale))) == runs, "\(text)")
            #expect(live.atRest(Self.speech(text, locale)).isEmpty, "twice: \(text)")
        }
        let whole = try #require(said.last).text, end = whole.hasSuffix(String(rest.prefix(while: { $0 != " " }))) ? String(rest.drop(while: { $0 != " " }).dropFirst()) : rest
        let sentence = whole.hasSuffix("um") ? whole + " monte de contas" : whole.hasSuffix("and do") ? whole + " a bunch of calculations" : whole + " " + end
        guard case let .finalTurn(tail)? = live.ingest(Self.speech(sentence, locale, isFinal: true)).last?.kind else { Issue.record("no rest"); return }
        #expect(tail.text == rest)

        // Called by its name, the same: one order at a time, and the rest of the sentence once.
        let pause = Self.rules(locale)
        var done: [String] = []
        for (text, runs) in said {
            for order in runs {
                #expect(pause.mayRunAlready(in: text, after: done) == order, "\(text)")
                let places = ["põe", "put"].contains(order.prefix(3))
                #expect(pause.opensAnApp(order) == !places)
                #expect((done.last.map { pause.goesOn(order, with: $0) } ?? false) == places)
                // Told that it goes on with the opening, it is still all there is to do.
                if places { #expect(pause.rest(of: done.last!, in: order) == .request(order, continues: false)) }
                done.append(order)
            }
            #expect(pause.mayRunAlready(in: text, after: done) == nil, "\(text)")
        }
        #expect(pause.rest(of: done.joined(separator: ", "), in: sentence) == .request(rest, continues: false))
    }

    @Test("a name that may still grow, two applications by one name, and no name wait", arguments: [
        "abre o app calendário na", "abre o app na", "abre na", "abre o na", "open the", "open on the", "abre o Terminal", "abre o Terminal n", "abre o Terminal na planilha",
        "abre o Desconhecido na", "abre o 1Password na", "escreve abre o Terminal na", "não abre o Terminal na", "põe o terminal na", "o Terminal na",
        "open Terminal on", "abre uma janela na", "abre o Terminal da", "abre o Terminal a", "abre o WhatsApp no", "abre o Terminal no", "abre o app calculadora no",
    ])
    func waitsForTheName(text: String) {
        #expect(pause.mayRunAlready(in: text, after: []) == nil)
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        #expect(live.atRest(Self.speech(text, "pt-BR")).isEmpty)
    }

    @Test("the side that comes only with the end of the sentence is done by itself, and nothing before it again", arguments: [
        ("pt-BR", "abre o Terminal na direita e depois a calculadora na", "esquerda", ["põe Calculadora na esquerda"], nil as String?),
        ("pt-BR", "abre o Terminal na", "direita e faz várias contas", ["põe Terminal na direita"], "e faz várias contas"),
        ("en-US", "open Terminal on the", "left, and do some math", ["put Terminal on the left"], "and do some math"),
        ("pt-BR", "abre o Terminal na", "direita do Mail", [], "abre o Terminal na direita do Mail"),
        ("pt-BR", "abre o Terminal na", "direita, não, o Mail", [], "abre o Terminal na direita, não, o Mail"),
    ])
    func theSideWithTheFinal(locale: String, partial: String, end: String, placed: [String], rest: String?) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        _ = live.atRest(Self.speech(partial, locale))
        let requests = live.ingest(Self.speech(partial + " " + end, locale, isFinal: true))
        #expect(Self.orders(requests) == placed)
        switch requests.last?.kind {
        case let .finalTurn(tail)?: #expect(tail.text == rest)
        case .finalHandled?: #expect(rest == nil)
        default: Issue.record("no end")
        }
    }

    /// Who calls by name hears the end only once, with what ran before it.
    @Test("called by its name, the side that comes only with the end of the sentence is still asked for", arguments: [
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita", "põe Terminal na direita"),
        ("pt-BR", "abre o Terminal", "Abre o Terminal na direita, por favor.", "põe Terminal na direita"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita e depois a Calculadora na esquerda", "põe Terminal na direita e a Calculadora na esquerda"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita e faz várias contas", "põe Terminal na direita e faz várias contas"),
        ("pt-BR", "abre o Terminal, põe Terminal na direita, abre Calculadora", "abre o Terminal na direita e depois a Calculadora na esquerda", "põe Calculadora na esquerda"),
        ("en-US", "open Terminal", "open Terminal on the right", "put Terminal on the right"),
        ("en-US", "open Terminal", "open Terminal on the right and then the Calculator on the left", "put Terminal on the right and the Calculator on the left"),
        ("en-US", "open Terminal", "open Terminal on the right and do some math", "put Terminal on the right and do some math"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita do Mail", "abre o Terminal na direita do Mail"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita, abre o Mail e escreve oi", "põe Terminal na direita, abre o Mail e escreve oi"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na esquerda e o Notas na direita do Mail", "abre o Terminal na esquerda e o Notas na direita do Mail"),
        // Open already, and opened again at its name alone.
        ("pt-BR", "abre o Notas", "abre o Notas na direita", "põe Notas na direita"), ("en-US", "open Mail", "open Mail on the left and do some math", "put Mail on the left and do some math"),
    ])
    func theSideAfterTheName(locale: String, done: String, sentence: String, rest: String) {
        #expect(Self.rules(locale).rest(of: done, in: sentence, opened: true) == .request(rest, continues: false))
    }

    @Test("the name was all: nothing is asked again", arguments: ["abre o Terminal na", "abre o Terminal", "abre o Terminal, por favor", "abre Terminal na"])
    func onlyTheName(final: String) {
        if final.hasPrefix("abre o") {
            #expect(pause.rest(of: "abre o Terminal", in: final) == .nothing)
            #expect(pause.rest(of: "abre o Notas", in: final.replacingOccurrences(of: "Terminal", with: "Notas")) == .nothing)
        }
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        #expect(Self.orders(live.atRest(Self.speech("abre o Terminal na", "pt-BR"))) == ["abre o Terminal"])
        guard case .finalHandled? = live.ingest(Self.speech(final, "pt-BR", isFinal: true)).last?.kind else { Issue.record("something is left"); return }
    }

    /// "No" is said of a browser, of work and of a phone more than of a side: the application named first may not be the one that opens.
    @Test("with \"no\" nothing opens before a place of the screen is named", arguments: [
        "abre o WhatsApp no Chrome", "abre o WhatsApp no Google Chrome", "abre o WhatsApp no navegador", "abre o Spotify no Safari", "abre o Notas no trabalho",
        "abre o Notas no celular", "open Spotify in Safari",
    ])
    func noIsNotYetAPlace(sentence: String) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        let words = sentence.split(separator: " ")
        for count in 4...words.count {
            let said = words.prefix(count).joined(separator: " ")
            #expect(Self.orders(live.atRest(Self.speech(said, "pt-BR"))).isEmpty, "\(said)")
            #expect(pause.mayRunAlready(in: said, after: []) == nil, "\(said)")
        }
        let requests = live.ingest(Self.speech(sentence, "pt-BR", isFinal: true))
        guard requests.count == 1, case let .finalTurn(whole)? = requests.first?.kind else { Issue.record("not whole"); return }
        #expect(whole.text == sentence)
    }

    @Test("a stop at the end is the last word: no window is placed after it", arguments: [
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita, para"), ("pt-BR", "abre o Terminal", "Abre o Terminal na direita para."), ("pt-BR", "abre o Terminal", "Abre o Terminal na direita. Para."),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita, não, para"), ("pt-BR", "abre o Terminal", "Abre o Terminal na direita, não para."), ("pt-BR", "abre o Terminal", "abre o Terminal na direita, stop"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita, deixa"), ("pt-BR", "abre o Terminal", "abre o Terminal na direita, pare"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita, chega"), ("pt-BR", "abre o Terminal", "abre o Terminal na direita, espera"),
        ("pt-BR", "abre o Terminal", "abre o Terminal na direita e a Calculadora na esquerda, para"),
        ("pt-BR", "abre o Terminal, põe Terminal na direita", "abre o Terminal na direita e a Calculadora na esquerda, para"),
        ("en-US", "open Terminal", "open Terminal on the right, stop"), ("en-US", "open Terminal", "open Terminal on the right, wait"),
    ])
    func stopsAtTheEnd(locale: String, done: String, sentence: String) {
        let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) }, locale: locale)
        switch pause.rest(of: done, in: sentence) {
        case .nothing: break
        // The opening is what is taken back, by who reads it.
        case let .request(rest, _): #expect(["não, para", "não para.", "deixa"].contains { sentence.hasSuffix($0) } && rest == sentence, "\(rest)")
        case let .instead(whole): Issue.record("asked again: \(whole)")
        }
        #expect(pause.mayRunAlready(in: sentence, after: done.components(separatedBy: ", ")) == nil)
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        _ = live.atRest(Self.speech(done.components(separatedBy: ", ")[0] + (locale == "pt-BR" ? " na" : " on the"), locale))
        let last = live.ingest(Self.speech(sentence, locale, isFinal: true))
        #expect(Self.orders(last).isEmpty)
    }

    @Test("what only looks like a stop at the end is not lost", arguments: [
        ("abre o Terminal na direita, para a música", "abre o Terminal na direita, para a música"),
        ("abre o Terminal na direita, pausa", "põe Terminal na direita, pausa"),
        ("abre o Terminal na direita, para, abre o Mail", "põe Terminal na direita, abre o Mail"),
    ])
    func noStopAtTheEnd(sentence: String, rest: String) {
        #expect(pause.rest(of: "abre o Terminal", in: sentence) == .request(rest, continues: false))
    }

    @Test("\"no lado\", \"no canto\", \"no meio\" and \"no topo\" are places", arguments: ["lado", "canto", "meio", "topo"])
    func noWithAPlace(place: String) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        #expect(live.atRest(Self.speech("abre o Terminal no", "pt-BR")).isEmpty)
        #expect(Self.orders(live.atRest(Self.speech("abre o Terminal no \(place)", "pt-BR"))) == ["abre o Terminal"])
        #expect(pause.mayRunAlready(in: "abre o Terminal no \(place)", after: []) == "abre o Terminal")
        guard place == "lado" else { return }
        #expect(Self.orders(live.atRest(Self.speech("abre o Terminal no lado direito", "pt-BR"))) == ["põe Terminal na direita"])
        #expect(live.ingest(Self.speech("abre o Terminal no lado direito", "pt-BR", isFinal: true)).last?.kind == .finalHandled)
    }

    @Test("what comes after the name is no place: the rest goes whole to the end", arguments: [
        "abre o Notas na pasta Trabalho", "abre o Notas na pasta Trabalho e escreve bom dia", "abre o Notas na planilha",
    ])
    func noPlaceAfterAll(sentence: String) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        #expect(live.atRest(Self.speech("abre o Notas " + sentence.split(separator: " ")[3], "pt-BR")).count == 1)
        #expect(Self.orders(live.atRest(Self.speech(sentence, "pt-BR"))).isEmpty)
        guard case let .finalTurn(rest)? = live.ingest(Self.speech(sentence, "pt-BR", isFinal: true)).last?.kind else { Issue.record("no rest"); return }
        #expect(rest.text == sentence)
        #expect(pause.rest(of: "abre o Notas", in: sentence) == .request(sentence, continues: false))
    }

    @Test("an opening that did not come takes its place with it", arguments: [true, false])
    func revoked(placed: Bool) throws {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) })
        let sentence = "abre o Terminal na direita"
        let opening = try #require(live.atRest(Self.speech("abre o Terminal na", "pt-BR")).first)
        let placing = try #require(live.atRest(Self.speech(sentence, "pt-BR")).first)
        #expect(live.handedOver(opening) && live.handedOver(placing) && live.actedCount == 1)
        live.revoke(placed ? placing : opening)
        guard case let .finalTurn(whole)? = live.ingest(Self.speech(sentence, "pt-BR", isFinal: true)).last?.kind else { Issue.record("nothing left"); return }
        #expect(whole.text == sentence)
    }

    // MARK: Still being said

    @Test("an order runs once the person is at the next one", arguments: [
        ("abre o Notas e cria", [], "abre o Notas"), ("open Notas and write", [], "open Notas"), ("abre o Notas e entra no", [], "abre o Notas"),
        ("rola pra baixo e abre o", [], "rola pra baixo"), ("pausa o vídeo e fecha a", [], "pausa o vídeo"),
        ("abre o Notas e abre o Mail e escreve", ["abre o Notas"], "abre o Mail"),
    ])
    func runsAlready(said: String, done: [String], order: String) {
        #expect(pause.mayRunAlready(in: said, after: done) == order)
        // And the end of the sentence does not ask for it again.
        let ran = (done + [order]).joined(separator: ", "), whole = said + " Mail"
        guard case let .request(rest, _) = pause.rest(of: ran, in: whole) else { return }
        #expect(rest != whole)
    }

    @Test("nothing runs before it is over, twice, or in a sentence that denies or takes back", arguments: [
        ("abre o", []), ("abre o Notas", []), ("abre o Notas e", []), ("rola pra baixo", []), ("abre o Notas e cria", ["abre o Notas"]),
        ("abre o Notas e não", []), ("não abre o Notas e abre o Mail", []), ("abre o Notas, não, abre o Mail", []),
        ("open Notas and don't", []), ("abre o Notas, aliás, abre o Mail", []), ("abre o Mail e escreve", ["abre o Notas"]),
        ("abre o Notas e fecha o Mail, aliás, o", []), ("open Notas and close Mail, actually, the", []), ("abre o Notas e abre o Mail, cancela", []),
        ("abre o Notas e espera", []), ("abre o Notas e rola pra baixo sem", []), ("abre o Notas e escreve que não", []),
        ("abre o Mail e rola pra baixo e escreve", ["abre o Notas"]), ("abre o Notas e abre o Mail, quer dizer, o", []),
        ("abre o Notas, ou melhor, abre o Mail", []), ("abre o Notas e rola pra baixo, na verdade", []), ("open Notas and close Mail, I mean, the", []),
        ("open Notas and close Mail, or rather, the", []),
    ] as [(String, [String])])
    func waitsMore(said: String, done: [String]) { #expect(pause.mayRunAlready(in: said, after: done) == nil) }

    @Test("in English \"no\" takes back what was said") func noInEnglish() {
        let english = RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()), applicationNames: { Catalog.apps.map(\.name) }, locale: "en-US")
        #expect(english.mayRunAlready(in: "open Notas and close Mail, the", after: []) == "open Notas")
        #expect(english.mayRunAlready(in: "open Notas and close Mail, no, the", after: []) == nil)
    }

    @Test("what writes, sends, closes, sounds, changes the sound or the video, is not whole alone or would stay open waits, and what comes after it too", arguments: [
        "fecha o Notas e abre o Mail", "escreve bom dia e abre o Mail", "manda um oi pra Ana e abre o Mail", "curte esse vídeo e abre o Mail",
        "toca a música e abre o Mail", "próxima música e abre o Mail", "aumenta o volume e abre o Mail", "muta e abre o Mail",
        "desce a página e abre o Mail", "page down and open Mail", "coloca legenda e abre o Mail", "pula dez segundos e abre o Mail", "sai do vídeo e abre o Mail",
        "vai pra aba 4 e abre o Mail", "continua rolando pra baixo e abre o Mail", "cria uma nova nota e abre o Mail", "apaga essa linha e rola pra baixo",
    ])
    func waitsForItsEnd(said: String) { #expect(pause.mayRunAlready(in: said + " e rola", after: []) == nil) }

    @Test("what is left after two orders ran")
    func restAfterTwo() {
        #expect(pause.rest(of: "abre o Notas, rola pra baixo", in: "Abre o Notas e rola pra baixo e fecha o Mail.") == .request("e fecha o Mail.", continues: false))
        #expect(pause.rest(of: "abre o Notas, rola pra baixo", in: "Abre o Notas e rola pra baixo.") == .nothing)
    }

    @Test("which orders ask for an app", arguments: [("abre o Notas", true), ("rola pra baixo", false), ("pausa o vídeo", false)])
    func opensAnApp(order: String, opens: Bool) { #expect(pause.opensAnApp(order) == opens) }

    @Test func whatOnlyGoesOnWithAPauseIsNotDoneTwice() {
        #expect(pause.rest(of: "pausa o vídeo", in: "pausa o vídeo daqui a dez minutos") == .request("pausa o vídeo daqui a dez minutos", continues: true))
    }
}
