import Foundation
import Testing
@testable import VersaillesCore

/// Two orders in one sentence: both are done here, or the model gets what is not. Neither is lost with nobody told.
@Suite("Two orders said in one breath")
struct TwoOrdersTests {
    private struct Apps: FastPathApplicationResolving {
        private static let apps = [("Safari", "com.example.safari"), ("Mail", "com.example.mail"), ("Calculadora", "com.example.calculator"), ("Calculator", "com.example.calculator")]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.apps.first { TextNormalizer.normalize($0.0) == TextNormalizer.normalize(name) }.map { FastPathApplication(displayName: $0.0, bundleID: $0.1) }
        }
        func isApplicationRunning(bundleID: String) -> Bool? { true }
    }

    private static let engine = FastPathEngine(appResolver: Apps(), system: .mac)

    private static func read(_ text: String, _ origin: RequestOrigin = .shortcut) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 0)
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin, soundWhileSaid: false),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static func lines(_ decision: FastPathDecision) -> [String] { decision.actions.map { (try? $0.line) ?? "?" } }

    /// Why `whole` loses one of the two; nil when it does not.
    private static func lost(_ whole: FastPathDecision, _ first: FastPathDecision, _ second: FastPathDecision, said last: String) -> String? {
        if whole.stop || whole.clarification != nil || whole.route == .ignore { return "\(whole.route), stop \(whole.stop), \(String(describing: whole.clarification))" }
        guard whole.route == .local else {
            guard !whole.actions.isEmpty else { return nil }
            let rest = TextNormalizer.normalize(whole.remainder ?? "")
            return rest.hasSuffix(TextNormalizer.normalize(last)) ? nil : "left for the model: \(rest)"
        }
        let isThere = [first, second].allSatisfy { one in
            one.actions.allSatisfy(whole.actions.contains) && (one.intent == nil || one.intent == whole.intent)
        }
        return isThere ? nil : "only \(lines(whole)) \(String(describing: whole.intent))"
    }

    /// One of each kind of order the grammar closes: a scroll, keys, a tab by its name, the sound, what plays, a window, a page, an opening.
    private static let portuguese = [
        "rola pra baixo", "continua rolando pra baixo", "vai pro topo", "próxima aba", "fecha a aba", "vai pra aba do Correio", "nova aba", "volta", "recarrega a página",
        "aumenta o volume", "muta o som", "pausa o vídeo", "próxima música", "tela cheia", "minimiza a janela", "abre o Safari", "abre os ajustes de som", "desfaz", "aperta escape", "cria uma nota",
    ]
    private static let english = [
        "scroll down", "keep scrolling down", "go to the top", "next tab", "close the tab", "go to the Budget tab", "new tab", "go back", "reload the page",
        "turn the volume up", "mute the sound", "pause the video", "next song", "full screen", "minimize the window", "open Safari", "open Sound settings", "undo", "press escape", "create a note",
    ]

    @Test("every pair, in both orders", arguments: [(portuguese, [" e ", " e depois ", " aí ", ", "]), (english, [" and ", " and then ", " then ", ", "])])
    func pairs(_ orders: [String], _ joints: [String]) {
        let alone = orders.map { ($0, Self.read($0)) }
        for (text, decision) in alone { #expect(FastPathEngine.isWholeOrder(decision), "\(text) is no order by itself: \(decision)") }
        for (first, one) in alone {
            for (second, other) in alone where second != first {
                for joint in joints {
                    let text = first + joint + second
                    if let lost = Self.lost(Self.read(text), one, other, said: second) { Issue.record("\(text): \(lost)") }
                }
            }
        }
    }

    @Test("one that only the model does, before or after", arguments: [
        "rola pra baixo e manda um e-mail pra Ana", "manda um e-mail pra Ana e rola pra baixo", "próxima aba, resume a página", "aumenta o volume e me diz que horas são",
        "me diz que horas são em Tóquio e rola pra baixo", "go forward and scroll down", "scroll down and send an email to Ana", "send an email to Ana and scroll down", "next tab, summarize the page",
    ])
    func oneForTheModel(_ text: String) {
        let decision = Self.read(text)
        #expect(decision.route == .planner && decision.actions.isEmpty && decision.intent == nil, "\(text): \(decision)")
    }

    @Test("the opening is still done at once, and the rest goes on", arguments: [
        ("abre o Safari, próxima aba", "próxima aba"), ("abre a calculadora aí tela cheia", "tela cheia"), ("open Safari, mute the sound", "mute the sound"),
    ])
    func openingFirst(_ text: String, _ rest: String) {
        let decision = Self.read(text)
        #expect(decision.route == .planner && decision.actions.count == 1 && decision.remainder == rest, "\(text): \(decision)")
    }

    /// The near misses: one order, with a joining word or a comma inside of it or around it.
    @Test("one order stays one", arguments: [
        "rola pra baixo, por favor", "rola pra baixo aí", "olha só, rola pra baixo", "deixa eu ver, rola pra baixo", "rola pra baixo e pronto", "rola pra baixo, para baixo",
        "vai para 1 hora e 20 minutos", "abre os ajustes de data e hora", "entra no Mercado Livre e pesquisa fone de ouvido", "fecha a aba Romeu e Julieta", "cria um e-mail novo",
        "scroll down, please", "let me see, scroll down", "open Date and Time settings", "go to the Romeo and Juliet tab",
    ])
    func oneOrder(_ text: String) {
        let decision = Self.read(text)
        #expect(FastPathEngine.isWholeOrder(decision), "\(text): \(decision)")
    }

    /// In a room, only what this Mac does by itself makes a second order: the rest may be said to somebody.
    @Test func inARoom() {
        for text in ["próxima aba e rola pra baixo", "reabre a aba e rola pra baixo", "aba anterior, aumenta o volume", "reopen the tab and then next song"] {
            #expect(Self.read(text, .openMicrophone).route == .planner, "\(text)")
        }
        // Talk, and nobody's order.
        for text in ["acho que não continua rolando pra baixo, rola pra cima", "ele falou próxima aba e rola pra baixo", "he said next tab and scroll down"] {
            let decision = Self.read(text, .openMicrophone)
            #expect(decision.route == .ignore && decision.actions.isEmpty, "\(text): \(decision)")
        }
        #expect(Self.read("rola pra baixo, pega o sal pra mim", .openMicrophone).actions == Self.read("rola pra baixo").actions)
    }
}
