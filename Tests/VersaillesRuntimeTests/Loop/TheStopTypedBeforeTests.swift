import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Apaga o ponto.", said right after a dictation that ended in one: the full stop the request before typed goes, and nothing else.
@Suite("The full stop the request before typed")
struct TheStopTypedBeforeTests {
    private static let delete = "press delete\ndone"

    @Test(arguments: [("pt-BR", "Digita Claude.", "Apaga o ponto."), ("pt-BR", "Digita Claude.", "apaga o ponto final."),
                      ("pt-BR", "Digita Claude.", "tira o ponto"), ("en-US", "type Claude.", "delete the period."),
                      ("en-US", "type Claude.", "delete the full stop")])
    func theStopGoes(_ locale: String, _ dictation: String, _ asked: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: [Self.delete])
        await desk.say(dictation, locale: locale)
        #expect(editor.text == "Claude.", "\(editor.text)")
        await desk.say(asked, locale: locale, after: .seconds(3))
        #expect(editor.text == "Claude", "\(editor.text) \(desk.steps)")
        #expect(desk.asked.isEmpty, "no question: \(desk.asked)")
    }

    @Test func nothingElseGoes() async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: ["press delete\npress delete\ndone"])
        await desk.say("Digita Café com pão.")
        await desk.say("Apaga o ponto.", after: .seconds(3))
        #expect(editor.text == "Café com pão", "\(editor.text)")
        #expect(editor.sent.filter { $0 == "delete" }.count == 1, "one key: \(editor.sent)")
    }

    @Test func withoutAStopAtTheCursorNothingGoes() async {
        let noStop = EditorOnScreen(corrections: .none), first = Desk(noStop, plans: [Self.delete])
        await first.say("Digita Claude")
        await first.say("Apaga o ponto.", after: .seconds(3))
        #expect(noStop.text == "Claude" && !noStop.sent.contains("delete"), "\(noStop.sent)")

        let moved = EditorOnScreen(corrections: .none), second = Desk(moved, plans: [Self.delete])
        await second.say("Digita Claude.")
        moved.click(after: "Clau")
        await second.say("Apaga o ponto.", after: .seconds(3))
        #expect(moved.text == "Claude." && !moved.sent.contains("delete"), "\(moved.sent)")

        let own = EditorOnScreen("Oi. Hoje.", corrections: .none), third = Desk(own, plans: [Self.delete])
        await third.say("Apaga o ponto.")
        #expect(own.text == "Oi. Hoje." && !own.sent.contains("delete"), "\(own.sent)")
    }
}
