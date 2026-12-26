import Foundation
import Testing
@testable import VersaillesCore

private struct Installed: FastPathApplicationResolving {
    static let names = ["Notas", "Mail", "Safari", "Calculadora", "Música", "GitHub"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
}

@Suite("An opening that ran and was taken back")
struct OpeningTakenBackTests {
    private func taken(_ text: String, locale: String = "pt-BR") -> OpeningTakenBack? {
        OpeningTakenBack(text, opened: AppRef(bundleID: "com.example.Notas", name: "Notas", pid: 1), locale: locale,
                         fastPath: FastPathEngine(appResolver: Installed()))
    }

    @Test("the site of the last app, once, without a guessed address", arguments: [
        ("pt-BR", "abre o GitHub", "não o app, o site", "abre o site do GitHub"),
        ("pt-BR", "abre o GitHub", "não, o site", "abre o site do GitHub"),
        ("en-US", "open GitHub", "not the app, the website", "open the website of GitHub"),
    ])
    func site(locale: String, first: String, change: String, expected: String) throws {
        let engine = FastPathEngine(appResolver: Installed())
        let rules = RequestAtAPause(fastPath: engine, applicationNames: { Installed.names }, locale: locale)
        let app = AppRef(bundleID: "com.example.GitHub", name: "GitHub", pid: 1)
        let whole = first + ", " + change
        for text in [change, whole] {
            #expect(OpeningTakenBack(text, opened: app, locale: locale, fastPath: engine) == .replaced(by: expected))
        }
        #expect(rules.mayRunAlready(in: whole, after: [first]) == change)
        #expect(rules.mayRunAlready(in: whole, after: [first, change]) == nil)
        #expect(rules.rest(of: first + ", " + change, in: whole) == .nothing)
        #expect(rules.mayRunAlready(in: whole + " do banco", after: [first]) == nil)
        #expect(rules.mayRunAlready(in: whole, after: []) == nil)
        var live = LiveSpeechCoordinator(fastPath: engine, applicationNames: { Installed.names })
        let now = Date()
        var speech = Transcript(id: UUID(), text: first, isFinal: false, locale: locale, startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
        #expect(live.atRest(speech).count == 1)
        speech.text = whole
        let sent = try #require(live.atRest(speech).first)
        guard case let .immediate(order) = sent.kind else { Issue.record("expected site correction"); return }
        #expect(order.text == change)
        #expect(live.atRest(speech).isEmpty)
        speech.isFinal = true
        guard case .finalHandled? = live.ingest(speech).last?.kind else { Issue.record("repeated at release"); return }
    }

    /// From 16 recordings: what Apple writes for "não o app, o site" and "not the app, the website".
    @Test("the site as Apple's recognizer writes it, after the app opened and in one breath", arguments: [
        ("pt-BR", "abre o GitHub no app o site.", true), ("pt-BR", "abre o GitHub no aplicativo o site", true), ("pt-BR", "abre o GitHub na o aplicativo o site.", true), ("pt-BR", "Abre o GitHub no site.", true),
        ("pt-BR", "abre o GitHub não é o app, é o site", true), ("pt-BR", "abre o GitHub. Não, o site", true), ("pt-BR", "abre o GitHub não o site", true),
        ("en-US", "open GitHub, not the app, the website.", true), ("en-US", "open GitHub. No, not the ab. The website.", true),
        ("pt-BR", "abre o GitHub, não o site", false), ("pt-BR", "abre o GitHub e não o site", false), ("pt-BR", "abre o GitHub no app, não o site", false),
        ("pt-BR", "abre o GitHub não, o site do banco", false), ("pt-BR", "abre o GitHub e o site", false), ("pt-BR", "abre o GitHub na site", false), ("pt-BR", "abre o Notas, não o app, o site", false),
        ("en-US", "open GitHub, not the website", false), ("en-US", "open GitHub, no, not the website", false), ("en-US", "open the app, not the website", false),
    ])
    func siteAsHeard(locale: String, sentence: String, asks: Bool) {
        let engine = FastPathEngine(appResolver: Installed()), site = locale == "pt-BR" ? "abre o site do GitHub" : "open the website of GitHub"
        let app = AppRef(bundleID: "com.example.GitHub", name: "GitHub", pid: 1)
        #expect((OpeningTakenBack.request(inWhole: sentence, locale: locale, fastPath: engine) == site) == asks)
        #expect((OpeningTakenBack(sentence, opened: app, locale: locale, fastPath: engine) == .replaced(by: site)) == asks)
    }

    @Test func aSiteThatMayGoOnWaits() {
        let rules = RequestAtAPause(fastPath: FastPathEngine(appResolver: Installed()), applicationNames: { Installed.names }, locale: "pt-BR")
        #expect(rules.mayRunAlready(in: "abre o GitHub no site", after: ["abre o GitHub"]) == nil)
        #expect(rules.mayRunAlready(in: "abre o GitHub no app o site", after: ["abre o GitHub"]) == "no app o site")
    }

    @Test("a site, an app or another app said instead of a name no app has", arguments: [
        ("pt-BR", "abre a Wikipédia, não, o site", "abre o site da Wikipédia"),
        ("pt-BR", "abre a Wikipédia não o site", "abre o site da Wikipédia"),
        ("pt-BR", "Abre a Wikipédia. Não, o site.", "abre o site da Wikipédia"),
        ("pt-BR", "abre a Wikipédia, não, é o site", "abre o site da Wikipédia"),
        ("pt-BR", "abre a Wikipédia, não, a página", "abre o site da Wikipédia"),
        ("pt-BR", "abre o YouTube, não, o site", "abre o site do YouTube"),
        ("en-US", "open Wikipedia, no, the site", "open the website of Wikipedia"),
        ("en-US", "Open Wikipedia. No, the site.", "open the website of Wikipedia"),
        ("en-US", "open Wikipedia no the website", "open the website of Wikipedia"),
        ("en-US", "open Wikipedia, no, it's the website", "open the website of Wikipedia"),
        ("pt-BR", "abre a Wikipédia, não, o app", "abre o app Wikipédia"),
        ("pt-BR", "abre o GitHub, não, o programa", "abre o app GitHub"),
        ("pt-BR", "abre o Zimbro, não, é o aplicativo", "abre o app Zimbro"),
        ("en-US", "open Wikipedia, no, the app", "open the Wikipedia app"),
        ("pt-BR", "abre a Wikipédia, não, o Safari", "abre o Safari"),
        ("pt-BR", "abre o Zimbro, não, é a Calculadora", "abre a Calculadora"),
        ("en-US", "open Wikipedia. No, Safari.", "open Safari."),
        ("pt-BR", "abre a Wikipédia, não, abre o Safari", "abre o Safari"),
        ("en-US", "open Wikipedia, no, open Safari", "open Safari"),
    ])
    func saidAgain(locale: String, sentence: String, request: String) {
        let engine = FastPathEngine(appResolver: Installed())
        #expect(OpeningTakenBack.request(inWhole: sentence, locale: locale, fastPath: engine) == request)
    }

    @Test("talk, and a site nobody knows here, stay as they were said", arguments: [
        ("pt-BR", "abre o GitHub não, o site do banco"), ("pt-BR", "abre o Notas e escreve que não, o site caiu"), ("pt-BR", "abre o Notas e escreve que não é o app"),
        ("pt-BR", "abre a Wikipédia e diz que não, o site"), ("pt-BR", "abre a Wikipédia, não o site"), ("pt-BR", "abre a Wikipédia, não, o site caiu"),
        ("pt-BR", "abre o Zimbro, não, o site"), ("pt-BR", "abre a Wikipédia, não, o do banco"), ("pt-BR", "abre a Wikipédia, não o Safari"),
        ("pt-BR", "a Wikipédia não abre, o site"), ("pt-BR", "abre a Wikipédia"), ("pt-BR", "abre a Wikipédia e o site"),
        ("en-US", "open Wikipedia and say no, the site is down"), ("en-US", "open Wikipedia, not the site"), ("en-US", "open Wikipedia, no, not the website"),
        ("en-US", "open Zimbro, no, the site"),
        ("pt-BR", "abre a Wikipédia não abre o Safari"), ("pt-BR", "abre a Wikipédia, não abre o Safari"),
    ])
    func talk(locale: String, sentence: String) {
        #expect(OpeningTakenBack.request(inWhole: sentence, locale: locale, fastPath: FastPathEngine(appResolver: Installed())) == nil)
    }

    @Test("said live, nothing runs before the release, and the whole goes on to be read", arguments: [
        ("pt-BR", "abre a Wikipédia", "abre a Wikipédia, não, o site"), ("en-US", "Open Wikipedia.", "Open Wikipedia. No, the site."),
    ])
    func siteSaidLive(locale: String, first: String, whole: String) {
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: Installed()), applicationNames: { Installed.names })
        let now = Date()
        var speech = Transcript(id: UUID(), text: first, isFinal: false, locale: locale, startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
        #expect(live.atRest(speech).isEmpty)
        speech.text = whole
        #expect(live.atRest(speech).isEmpty)
        speech.isFinal = true
        guard case let .finalTurn(asked)? = live.ingest(speech).last?.kind else { Issue.record("expected the whole sentence"); return }
        #expect(asked.text == whole)
    }

    @Test func unknownSite() {
        #expect(taken("não o app, o site") == nil)
        #expect(taken("não, o site") == nil)
    }

    @Test("another app in its place", arguments: [
        ("não, o Safari", "abre o Safari"), ("não o Safari", "abre o Safari"), ("Não, abre o Safari.", "abre o Safari."), ("e não, o Safari", "abre o Safari"),
        ("aliás, o Safari", "abre o Safari"), ("quer dizer, o Safari", "abre o Safari"), ("ou melhor, abre o Safari", "abre o Safari"),
        ("na verdade, a Calculadora", "abre a Calculadora"), ("abre o Notas, não, o Safari", "abre o Safari"), ("abre o Notas e... não, o Safari", "abre o Safari"),
        ("não, não, o Safari", "abre o Safari"), ("não, pera, o Safari", "abre o Safari"), ("não, para, o Safari", "abre o Safari"), ("abre o Notas não o Safari", "abre o Safari"), ("não, espera, abre o Safari", "abre o Safari"), ("não, o Safári, por favor", "abre o Safári, por favor"),
        ("abre um Notas no o Safari.", "abre o Safari."), ("ou melhor ou Safari.", "abre Safari."), ("não, o Safari e escreve bom dia", "abre o Safari e escreve bom dia"),
    ])
    func replaced(said: String, request: String) { #expect(taken(said) == .replaced(by: request)) }

    @Test("the same in English", arguments: [
        ("no, Safari", "open Safari"), ("I mean Safari", "open Safari"), ("open Notas, actually, open Safari", "open Safari"),
        ("or rather Mail and write hello", "open Mail and write hello"),
    ])
    func replacedInEnglish(said: String, request: String) { #expect(taken(said, locale: "en-US") == .replaced(by: request)) }

    @Test("nothing in its place, and another request after it", arguments: [
        ("não, deixa pra lá e escreve bom dia", "escreve bom dia"), ("deixa pra lá, abre o Safari", "abre o Safari"), ("abre o Notas, não, cancela e abre o Mail", "abre o Mail"),
    ])
    func goneOn(said: String, request: String) { #expect(taken(said) == .goneOn(to: request)) }

    @Test("nothing in its place", arguments: ["não", "não, deixa pra lá", "deixa pra lá", "e cancela", "abre o Notas, não", "abre o Notas e esquece", "não, não", "não, deixa pra lá, obrigado", "não precisa",
                                                  "melhor não", "abre o Notas, na verdade não", "não, pode parar", "abre o Notas e... não", "não, não abre", "não abre, por favor"])
    func dropped(said: String) { #expect(taken(said) == .dropped) }

    @Test("the same in English", arguments: ["actually, don't", "never mind", "open Notas, no", "no, forget it"])
    func droppedInEnglish(said: String) { #expect(taken(said, locale: "en-US") == .dropped) }

    @Test("and what leaves it open", arguments: ["wait a second", "hold on", "stop", "open Notas and not Safari", "open Notas and no Safari", "open Safari, no, Mail", "no, stop the Mail", "no, thanks", "leave it"])
    func staysInEnglish(said: String) { #expect(taken(said, locale: "en-US") == nil) }

    @Test("what is about something else leaves it open", arguments: [
        "", "e escreve bom dia", "e abre o Safari", "e não fecha o Mail", "e não abre o Safari", "não abre o Safari", "abre o Notas, não abre o Safari", "aliás, cria uma nota", "na verdade, escreve bom dia",
        "não, o Notas", "não, o site do banco", "no Safari", "abre o Notas no Safari", "e escreve que não", "e escreve não, o Safari", "aliás", "abre o Notas", "abre o Notas do trabalho",
        "rola pra baixo, não, o Safari", "abre o Notas e não o Safari", "e não o Safari", "abre o Notas, não o Safari", "e abre o Safari, não, o Mail", "abre o Safari, não", "não, para a Calculadora", "não, para a música", "não, para, a música", "não, obrigado", "não, valeu", "não precisa de mais nada", "não quero mais nada", "espera um pouco", "abre o Notas, espera", "para", "não sei", "não, sim", "não, tá", "não, o meu", "não vai", "depois eu vejo", "não esquece de salvar", "e manda pra Ana, deixa pra lá",
    ])
    func stays(said: String) { #expect(taken(said) == nil) }
}
