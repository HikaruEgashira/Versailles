import Foundation
import Testing
@testable import VersaillesCore

private struct Apps: FastPathApplicationResolving {
    var names = ["Notas", "Notes", "Slack", "Editor de Texto", "Visual Studio Code", "Safari"]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }.map { FastPathApplication(displayName: $0, bundleID: "test.\($0)") }
    }
}

/// The grammar alone, as partial speech reads it: the application a text goes to is never typed with it.
@Suite("Where a text goes is not the text")
struct TypingDestinationTests {
    private func read(_ request: String, apps: Apps = Apps(), front: String? = nil) -> CommandMatch {
        let screen = front.map {
            AccessibilitySnapshot(app: AppRef(bundleID: "test.front", name: $0, pid: 1), windowTitle: "", elements: [], capturedAt: Date(timeIntervalSince1970: 0))
        }
        return FastPathEngine(appResolver: apps).grammar.parse(normalized: TextNormalizer.normalize(request), originalRemainder: request, snapshot: screen,
                                                              lastActionLine: nil)
    }

    private func typed(_ request: String, apps: Apps = Apps(), front: String? = nil) -> String? {
        guard case let .local(actions) = read(request, apps: apps, front: front), case let .typeText(text, _)? = actions.first else { return nil }
        return text
    }

    @Test("Said with an application that is installed, nothing is typed here and the request goes on", arguments: [
        "escreve bom dia no Notas", "digita bom dia no Slack", "escreve bom dia na Notas", "escreve bom dia no Editor de Texto",
        "escreve comprar leite nas Notas", "escreve comprar leite nos Notes", "write buy milk in the Notes", "type buy milk into Notes",
        "escreve bom dia no meu Slack", "escreve bom dia no app Notas", "escreve bom dia no Notas por favor",
        "type good morning in Notes", "write good morning in Visual Studio Code", "write good morning in the Notes app",
        "write good morning into Slack, please", "escreve \"bom dia\" no Notas",
    ])
    func installed(request: String) {
        guard case .noMatch(.openEndedTask) = read(request) else {
            Issue.record("\(request) → \(read(request))")
            return
        }
    }

    @Test("An application that is only open counts too")
    func open() {
        #expect(typed("escreve bom dia no Obsidian", front: "Obsidian") == nil)
        #expect(typed("escreve bom dia no Obsidian") == "bom dia no Obsidian")
        #expect(typed("escreve comprar leite nas Obsidian", front: "Obsidian") == nil)
    }

    @Test("A name that is no application stays in the text", arguments: [
        ("escreve me liga no celular", "me liga no celular"), ("type see you in Paris", "see you in Paris"),
        ("escreve reunião na sala dois", "reunião na sala dois"), ("escreve moro no Rio", "moro no Rio"),
        ("escreve as contas nas costas do papel", "as contas nas costas do papel"),
        ("escreve bom dia em casa", "bom dia em casa"), ("write good morning at home", "good morning at home"),
        ("write see you in the morning", "see you in the morning"), ("digita o Slack caiu", "o Slack caiu"),
        ("escreve cheguei no Slack agora mesmo pessoal", "cheguei no Slack agora mesmo pessoal"),
    ])
    func elsewhere(request: String, text: String) {
        #expect(typed(request) == text)
    }

    @Test("Between quotes, or after a colon that follows the verb, it is all the text", arguments: [
        ("escreve \"bom dia no Notas\"", "bom dia no Notas"), ("type 'see you in Slack'", "see you in Slack"),
        ("escreve: bom dia no Notas", "bom dia no Notas"),
        ("escreve \"comprar leite nas Notas\"", "comprar leite nas Notas"),
        ("escreve: comprar leite nos Notes", "comprar leite nos Notes"),
        ("write \"buy milk in the Notes\"", "buy milk in the Notes"),
        ("write: buy milk into Notes", "buy milk into Notes"),
    ])
    func marked(request: String, text: String) {
        #expect(typed(request) == text)
    }

    @Test("Without the application, the same words are typed whole", arguments: [
        "escreve bom dia no Notas", "escreve comprar leite nas Notas", "escreve comprar leite nos Notes",
        "write buy milk in the Notes", "type buy milk into Notes",
    ])
    func notInstalled(request: String) {
        let verb = request.contains("escreve") ? "escreve " : request.contains("write") ? "write " : "type "
        #expect(typed(request, apps: Apps(names: ["Safari"])) == String(request.dropFirst(verb.count)))
    }

    /// "Escreve que eu moro no Rio" says what to write, and is the model's with or without applications: no part of it is cut off.
    @Test func toldAsBefore() {
        let request = "escreve que eu moro no Rio"
        #expect(typed(request) == typed(request, apps: Apps(names: [])))
    }
}
