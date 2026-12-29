import Foundation
import Testing
@testable import VersaillesCore

/// What one sentence asks for is done once and whole: a quoted title is one name, the final of a held sentence does not do again what
/// ran, a key said after a dictation is pressed, and two keys need no model.
@Suite("One sentence, each thing once")
struct SaidInOneSentenceTests {
    private struct Apps: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            ["Finder", "Safari"].first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func isApplicationRunning(bundleID: String) -> Bool? { true }
    }

    private static let engine = FastPathEngine(appResolver: Apps(), system: .mac)

    private static func transcript(_ text: String, final: Bool = true) -> Transcript {
        let now = Date(timeIntervalSince1970: 0)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "test", origin: .shortcut)
    }

    private static func read(_ text: String) -> FastPathDecision {
        engine.evaluate(transcript: transcript(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    /// What the session is given of `sentence`, held: `partial` still for a moment, or through a pause, and then the whole of it.
    private static func given(_ partial: String, _ sentence: String, paused: Bool) -> (early: [String], all: [Transcript]) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: engine, applicationNames: { ["Finder", "Safari"] }, now: { clock.instant })
        var requests = live.ingest(transcript(partial, final: false))
        clock.instant += LiveSpeechSegmenter.stabilityDelay
        requests += live.poll()
        if paused {
            clock.instant += LiveSpeechSegmenter.pauseDelay
            requests += live.poll()
        }
        let early = requests.count
        requests += live.ingest(transcript(sentence))
        let sent = requests.map { request -> Transcript? in
            switch request.kind {
            case let .immediate(sent), let .clauseTurn(sent), let .finalTurn(sent): sent
            default: nil
            }
        }
        return (sent.prefix(early).compactMap { $0?.text }, sent.compactMap { $0 })
    }

    /// Each cut at a word, still and through a pause: the actions of all that the session is given.
    private static func everyCut(_ sentence: String, from first: Int = 1) -> [(cut: String, actions: [Action], given: [String])] {
        let words = sentence.split(separator: " ")
        return (first..<words.count).flatMap { end in
            [false, true].map { paused in
                let partial = words.prefix(end).joined(separator: " ")
                let all = given(partial, sentence, paused: paused).all
                return ("\(partial) | paused=\(paused)", all.flatMap { read($0.text).actions }, all.map(\.text))
            }
        }
    }

    private static func isOpening(_ action: Action) -> Bool { if case .openApplication = action { true } else { false } }

    // MARK: - Quotes

    @Test("nothing between quotes is another order", arguments: [
        "abre o vídeo “Gato astronauta e pausa”", "abre o vídeo \"Gato astronauta e coloca em tela cheia\"", "abre o vídeo «Gato astronauta, pausa»",
        "abre o vídeo “Gato astronauta e avança 10 segundos”", "abre o vídeo “Gato astronauta e vai pro minuto 5”",
        "open the video “Astronaut cat and pause”", "open the video “Astronaut cat and then go to minute 5”",
    ])
    func quoted(_ text: String) {
        #expect(NextOrder.after(text, firstPart: { _ in true }) == nil, "\(text)")
        #expect(NextOrder.split(text) == nil, "\(text)")
        for (cut, _, given) in Self.everyCut(text) { #expect(given == [text], "\(cut): \(given)") }
    }

    @Test("an order after the closing quote is still an order", arguments: [
        ("abre o vídeo “Gato astronauta e pausa” e pausa", "pausa"), ("open the video “Astronaut cat and pause” and pause it", "pause it"),
        ("abre o vídeo “Gato astronauta”, coloca em tela cheia", "coloca em tela cheia"),
    ])
    func afterTheQuote(_ text: String, _ order: String) {
        #expect(NextOrder.after(text, firstPart: { _ in true }) == order, "\(text)")
    }

    // MARK: - The final of a held sentence

    @Test("an application opened by the partial is not opened again by the final", arguments: [
        "abre o Finder aí aperta enter", "abre o Safari e depois aperta enter", "abre o Safari aí aumenta o volume",
        "open Finder then press enter", "open Safari and then press enter", "open Safari and then turn up the volume",
    ])
    func openedOnce(_ sentence: String) {
        for (cut, actions, given) in Self.everyCut(sentence) {
            #expect(actions.count(where: Self.isOpening) <= 1, "\(cut): \(given)")
        }
    }

    @Test("two openings asked for are two", arguments: ["abre o Finder e abre o Finder", "open Finder and open Finder"])
    func askedTwice(_ sentence: String) {
        let name = sentence.hasPrefix("abre") ? "abre o Finder" : "open Finder"
        let all = Self.given(name, sentence, paused: true)
        #expect(all.early == [name] && all.all.map(\.text).count == 2 && all.all.last?.text.hasSuffix(name) == true, "\(all)")
    }

    // MARK: - Two keys

    @Test("two orders that are a scroll or a key are both done with no model, in the order said", arguments: [
        ("rola pra baixo e minimiza a janela", "rola pra baixo", "minimiza a janela"), ("próxima aba e rola pra baixo", "próxima aba", "rola pra baixo"),
        ("scroll down and minimize the window", "scroll down", "minimize the window"), ("next tab and scroll down", "next tab", "scroll down"),
    ])
    func bothHere(_ sentence: String, _ first: String, _ second: String) {
        let decision = Self.read(sentence)
        #expect(decision.route == .local && decision.actions == Self.read(first).actions + Self.read(second).actions, "\(decision)")
        // Cut inside the first order, the person stopped in the middle of it.
        for (cut, actions, given) in Self.everyCut(sentence, from: first.split(separator: " ").count) {
            #expect(actions == decision.actions, "\(cut): \(given)")
        }
    }

    @Test("with anything else the two go to the model", arguments: [
        "fecha a aba e rola pra baixo", "rola pra baixo e aperta enter", "rola pra baixo e aumenta o volume", "rola pra baixo e apaga isso",
        "close the tab and scroll down", "scroll down and press enter",
    ])
    func stillTheModel(_ text: String) {
        #expect(Self.read(text).route == .planner, "\(text): \(Self.read(text))")
    }

    // MARK: - A key after a dictation

    @Test("a key said after a dictated sentence is pressed, not written", arguments: [
        ("digita bom dia. Aperta enter", "digita bom dia"), ("escreve até amanhã. Aperta o enter.", "escreve até amanhã"),
        ("type Hello. Press enter", "type Hello"), ("type see you. Press the enter key", "type see you"),
    ])
    func keyAfter(_ text: String, _ dictation: String) throws {
        let actions = Self.read(text).actions
        let enter = Action.press(try KeyCombo(key: "return", modifiers: []))
        #expect(actions == Self.read(dictation).actions + [enter], "\(text): \(actions)")
        #expect(Self.read(dictation).actions.count == 1, "\(dictation)")
    }

    @Test("a key said after the dictation with a connector is pressed, in one sentence", arguments: [
        ("Digita ls e dá Enter.", "ls"), ("digita ls e aperta enter", "ls"), ("Digita ls e pressiona enter", "ls"),
        ("digita ls e dá o enter", "ls"), ("escreve ls e dá enter", "ls"), ("type ls and press enter", "ls"),
        ("Digita ls, e dá Enter.", "ls"), ("digita git status e dá enter", "git status"), ("digita ls e dá tab", "ls"),
        ("digita ls e depois dá enter", "ls"), ("digita ls e da enter", "ls"),
    ])
    func keyWithConnector(_ text: String, _ dictation: String) throws {
        let actions = Self.read(text).actions
        let key: KeyCombo = try KeyCombo(key: text.hasSuffix("tab") ? "tab" : "return", modifiers: [])
        #expect(actions == [.typeText(text: dictation, into: nil), .press(key)], "\(text): \(actions)")
    }

    @Test("what stays all text, with the key in it", arguments: [
        "Digita: pão e dá para todos.", "digita ls e dá para todos", "digita ls e dá boas-vindas", "digita o aviso: aperta enter",
        "digita bom dia, aperta enter", "digita 'oi e dá enter'", "digita ls e dá enter para sair",
    ])
    func stillText(_ text: String) {
        let actions = Self.read(text).actions
        #expect(actions.count == 1, "\(text): \(actions)")
        if case let .typeText(written, _)? = actions.first {
            #expect(TextNormalizer.normalize(written).contains("enter") || TextNormalizer.normalize(written).contains("todos") || TextNormalizer.normalize(written).contains("vindas"), "\(written)")
        }
    }

    @Test("a text with no clear end is all written", arguments: [
        "digita Oi mãe, manda um beijo", "digita bom dia, aperta enter", "digita \"bom dia. Aperta enter\"", "digita “bom dia. Aperta enter”",
        "digita o aviso: aperta enter", "digita bom dia. Aperta o botão salvar", "digita bom dia. Aperta enter para sair",
        "type \"Hello. Press enter\"", "type Hello, press enter", "type Hello. Press enter to leave",
    ])
    func allWritten(_ text: String) {
        let actions = Self.read(text).actions
        #expect(actions.count <= 1, "\(text): \(actions)")
        if case let .typeText(written, _)? = actions.first {
            let kept = TextNormalizer.normalize(written)
            #expect(["enter", "beijo", "salvar"].contains(where: kept.contains), "\(written)")
        }
    }

    @Test(arguments: [
        ("type ‘Hello. Press tab’", "Hello. Press tab"), ("type 'Hello. Press escape'", "Hello. Press escape"),
        ("digita 'oi. Aperta tab'", "oi. Aperta tab"), ("digita ‘bom dia. Aperta enter’", "bom dia. Aperta enter"),
        ("type 'Hello. Press enter'", "Hello. Press enter"), ("type 'Don’t. Press tab'", "Don’t. Press tab"),
    ])
    func singleQuotesKeepTheKeyInTheText(_ text: String, _ literal: String) {
        #expect(Self.read(text).actions == [.typeText(text: literal, into: nil)])
    }

    /// The article before a name, and the apostrophe of an owner, leave the order after them where it was.
    @Test(arguments: [("abre o arquivo relatório e rola pra baixo", "rola pra baixo"), ("open the file report and then scroll down", "scroll down"),
                      ("abre o arquivo relatório e fecha a janela", "fecha a janela")])
    func aFileNameEndsBeforeTheNextOrder(_ text: String, _ order: String) {
        #expect(NextOrder.split(text)?.orders == order, "\(String(describing: NextOrder.split(text)))")
    }

    @Test func theApostropheOfAnOwnerOpensNoQuote() {
        #expect(Self.given("open the Johns' folder and scroll down", "open the Johns' folder and scroll down", paused: true).early
            == ["open the Johns' folder", "scroll down"])
    }

    @Test(arguments: ["volta o vídeo 10 segundos", "volta para o vídeo anterior"])
    func movingAVideoWaitsForNothing(_ text: String) {
        #expect(!Self.given(text, text, paused: true).early.isEmpty)
    }

    @Test(arguments: ["abre o vídeo cancela", "abre o vídeo, não, para"])
    func aStopSaidAfterAVideoIsNotHeld(_ text: String) {
        #expect(!Self.given(text, text, paused: true).early.isEmpty)
    }
}
