import Foundation
import Testing
import VersaillesCore
@testable import VersaillesLinux

@Suite("The question on the pill", .timeLimit(.minutes(1)))
struct LinuxQuestionTests {
    private let gnome = FakeShell()
    private let host: LinuxUIHost, overlay: WindowsOverlay

    init() {
        let host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: gnome.way)), overlay = WindowsOverlay(host: host)
        host.onAction = { overlay.handleAction($0) }
        (self.host, self.overlay) = (host, overlay)
    }

    private func question(_ summary: String = "Enviar para Ana?", shown: String? = nil, risk: RiskLevel = .high) -> ConfirmationRequest {
        var question = ConfirmationRequest(id: UUID(), summary: summary, risk: risk, step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .user),
                                           expiresAt: Date().addingTimeInterval(3600))
        question.shown = shown
        return question
    }

    private func answer(_ kind: String, to question: ConfirmationRequest) {
        gnome.tell(kind, #"{"id":"\#(question.id.uuidString)"}"#, lasts: .seconds(60))
    }

    private var said: [String] { gnome.everythingAsked.filter { $0.method == "Say" }.map(\.arguments) }

    @Test("A yes that comes before the question could be read is none, and after that one is")
    func tooSoon() async throws {
        let question = question(), approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Ask")
        answer("approved", to: question)
        try await Task.sleep(for: .milliseconds(860))
        #expect(overlay.pendingConfirmationCount == 1)
        answer("approved", to: question)
        #expect(await approved.value)
        host.stop()
    }

    @Test("A no counts at once")
    func no() async {
        let question = question(), approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Ask")
        answer("denied", to: question)
        #expect(await !approved.value)
        host.stop()
    }

    @Test("Stopping everything refuses what was being asked, without waiting for anyone")
    func stop() async {
        let approved = Task { await overlay.requestConfirmation(question()) }
        await gnome.wasAsked("Ask")
        gnome.tell("stop")
        #expect(await !approved.value)
        host.stop()
    }

    @Test("A question takes the place of the one before, which is refused, and stays when that one ends")
    func another() async throws {
        let first = question("Apagar a pasta?"), second = question()
        let approvedFirst = Task { await overlay.requestConfirmation(first) }
        await gnome.wasAsked("Ask")
        let approvedSecond = Task { await overlay.requestConfirmation(second) }
        await gnome.wasAsked("Ask")
        #expect(await !approvedFirst.value)
        answer("denied", to: first)
        try await Task.sleep(for: .milliseconds(860))
        #expect(overlay.pendingConfirmationCount == 1 && !gnome.everythingAsked.contains { $0.method == "Hide" })
        answer("approved", to: second)
        #expect(await approvedSecond.value)
        host.stop()
    }

    @Test("What is never done is not even asked")
    func blocked() async {
        #expect(await !overlay.requestConfirmation(question(risk: .blocked)))
        #expect(await !overlay.requestConfirmation(question(" ")))
        #expect(!gnome.everythingAsked.contains { $0.method == "Ask" })
        host.stop()
    }

    @Test("The question is drawn with the words of the screen, and with no secret in it")
    func words() async throws {
        let approved = Task { await overlay.requestConfirmation(question("Digitar a senha?", shown: "Digitar em Banco “senha: hunter2hunter2”?")) }
        await gnome.wasAsked("Ask")
        let asked = try #require(gnome.everythingAsked.first { $0.method == "Ask" }?.arguments)
        #expect(asked.contains("Digitar em Banco") && !asked.contains("hunter2"))
        gnome.tell("stop")
        _ = await approved.value
        host.stop()
    }

    @Test("What was heard comes before what is wrong with the answer, and that before the invitation to speak")
    func hints() async {
        let question = question()
        await overlay.inviteSpokenAnswer("Segure Ctrl+Alt+Espaço e diga sim", to: question.id)
        let approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Invite")
        #expect(overlay.presentedHint == "Segure Ctrl+Alt+Espaço e diga sim")
        await overlay.showConfirmationHint("Não entendi")
        overlay.showAnswerWords("sim, pode")
        #expect(overlay.isAsking && overlay.presentedHint == "sim, pode")
        #expect(!overlay.showNotice("Versão nova", "Reinicie para atualizar"))
        overlay.showAnswerWords(nil)
        #expect(overlay.presentedHint == "Não entendi")
        gnome.tell("stop")
        _ = await approved.value
        #expect(!overlay.isAsking && overlay.presentedHint == nil)
        host.stop()
    }

    @Test("The same line said again goes out for a moment, and another one just takes its place")
    func blink() async throws {
        let question = question(), approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Ask")
        await overlay.showConfirmationHint("Diga “confirmar”")
        await overlay.showConfirmationHint("Diga “confirmar”")
        await overlay.showConfirmationHint("Segure o atalho")
        gnome.tell("stop")
        _ = await approved.value
        await gnome.wasAsked("Hide")
        let lines = try gnome.everythingAsked.filter { $0.method == "Hint" }.map {
            try #require(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: Any])["text"] as? String
        }
        #expect(lines == ["Diga “confirmar”", " ", "Diga “confirmar”", "Segure o atalho"])
        host.stop()
    }

    @Test("Who tried to answer has more time, on the pill and for the yes, and only the question it was given to")
    func moreTime() async throws {
        let question = question(), approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Ask")
        await overlay.giveMoreTime(to: UUID(), until: .distantPast)
        await overlay.giveMoreTime(to: question.id, until: Date().addingTimeInterval(600))
        #expect(overlay.pendingConfirmationCount == 1)
        // A time that is over ends it: the one of the question itself was an hour.
        await overlay.giveMoreTime(to: question.id, until: .distantPast)
        answer("approved", to: question)
        #expect(await !approved.value)
        let given = try gnome.everythingAsked.filter { $0.method == "MoreTime" }.map {
            try #require(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: Any])
        }
        #expect(given.allSatisfy { $0["id"] as? String == question.id.uuidString })
        #expect(given.compactMap { $0["seconds"] as? Int }.map { ($0 + 5) / 10 } == [60, 0])
        host.stop()
    }

    @Test("A notice of the app is drawn and said without a secret in it, and is not when the place is taken")
    func notice() async {
        for (answer, isShown) in [("true", true), ("false", false)] {
            let gnome = FakeShell { $0 == "Notice" ? answer : "null" }
            let host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: gnome.way))
            #expect(WindowsOverlay(host: host).showNotice("Não estou ouvindo", "O cartão 4111 1111 1111 1111 está no microfone") == isShown)
            host.overlayHide()
            await gnome.wasAsked("Hide")
            let asked = gnome.everythingAsked
            #expect(asked.contains { $0.method == "Notice" && $0.arguments.contains("Não estou ouvindo") })
            #expect(asked.contains { $0.method == "Say" } == isShown)
            #expect(!asked.contains { $0.arguments.contains("4111") })
            host.stop()
        }
    }

    @Test("The microphone still open says how long it listens, what it hears without a secret in it, and why that was set aside")
    func openMicrophone() async throws {
        overlay.showOpenMicrophone(remaining: 30, total: 60, ofTheSession: true)
        overlay.showOpenMicrophone(remaining: 29, total: 60, face: .words("o cartão é 4111 1111 1111 1111"))
        overlay.showOpenMicrophone(remaining: 28, total: 60, face: .explanation("Diga o nome antes"))
        overlay.hideOpenMicrophone()
        host.overlayHide()
        await gnome.wasAsked("Hide")
        let asked = try gnome.everythingAsked.filter { $0.method == "Microphone" }.map {
            try #require(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: Any])
        }
        try #require(asked.count == 4)
        #expect(asked[0]["remaining"] as? Int == 30 && asked[0]["total"] as? Int == 60 && asked[0]["ofTheSession"] as? Bool == true)
        #expect(asked[0]["words"] == nil && asked[0]["reason"] == nil)
        #expect((asked[1]["words"] as? String)?.contains("4111") == false)
        #expect(asked[2]["reason"] as? String == "Diga o nome antes")
        #expect(asked[3].isEmpty)
        #expect(said.count == 1 && said[0].contains("Diga o nome antes"))
        host.stop()
    }

    @Test("The question is said once, when it is drawn and with the words drawn, and what follows an end is said again")
    func saidWithTheQuestion() async {
        await overlay.show(state: .thinking, detail: nil)
        await overlay.show(state: .awaitingConfirmation, detail: "Clicar em “Enviar” do Correio")
        let approved = Task { await overlay.requestConfirmation(question("Clicar em “Enviar” do Correio", shown: "Enviar para Ana?")) }
        await gnome.wasAsked("Ask")
        gnome.tell("stop")
        _ = await approved.value
        await gnome.wasAsked("Hide")
        await overlay.show(state: .thinking, detail: nil)
        await overlay.show(state: .idle, detail: nil)
        await overlay.show(state: .thinking, detail: nil)
        await overlay.hide()
        await gnome.wasAsked("Hide")
        let states = said.filter { $0.contains(AgentState.thinking.dobraTitle) }.count
        #expect(states == 3 && said.filter { $0.contains("Enviar para Ana?") }.count == 1 && !said.contains { $0.contains("Correio") })
        let asked = gnome.everythingAsked.map(\.method)
        #expect(asked.firstIndex(of: "Ask")! < asked.lastIndex(of: "Say")!)
        host.stop()
    }

    @Test("What was drawn in the place of a question stays when the question ends, and a word typed too soon answers nothing")
    func covered() async throws {
        let question = question(), approved = Task { await overlay.requestConfirmation(question) }
        await gnome.wasAsked("Ask")
        let (actions, heard) = AsyncStream<WindowsUIAction>.makeStream()
        host.onAction = { [overlay] in overlay.handleAction($0); heard.yield($0) }
        gnome.tell("text", #"{"text":"sim"}"#, lasts: .seconds(60))
        await overlay.show(state: .acting, detail: "Enviando")
        answer("denied", to: question)
        #expect(await !approved.value)
        var next = actions.makeAsyncIterator()
        #expect(await next.next() == .confirmationResolved(requestID: question.id.uuidString, approved: false))
        #expect(!gnome.everythingAsked.contains { $0.method == "Hide" })
        host.stop()
    }

    @Test("The screen reader is told of the question, the state and the whole answer, once each, and never of an answer half written")
    func told() async {
        await overlay.show(state: .thinking, detail: nil)
        await overlay.show(state: .thinking, detail: nil)
        await overlay.showAnswer("São 5", isComplete: false)
        await overlay.showAnswer("São 5 horas.", isComplete: true)
        let approved = Task { await overlay.requestConfirmation(question("Enviar a senha: hunter2hunter2?")) }
        await gnome.wasAsked("Ask")
        gnome.tell("stop")
        _ = await approved.value
        await gnome.wasAsked("Hide")
        #expect(said.count == 3)
        #expect(said.first?.contains(AgentState.thinking.dobraTitle) == true && said.dropFirst().first?.contains("São 5 horas.") == true)
        #expect(said.last?.contains("Enviar a senha") == true && said.last?.contains("hunter2") == false)
        host.stop()
    }
}
