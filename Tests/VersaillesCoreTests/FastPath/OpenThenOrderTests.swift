import Foundation
import Testing
@testable import VersaillesCore

/// "Abre X e …" that ends in one obvious thing: a folder, a page, a search or some words to write.
@Suite("Opening an application for one obvious thing")
struct OpenThenOrderTests {
    private struct Apps: FastPathApplicationResolving {
        var system: HostSystem = .mac
        private static let mac: [(String, String)] = [
            ("Notas", "com.apple.Notes"), ("Notes", "com.apple.Notes"), ("Editor de Texto", "com.apple.TextEdit"), ("TextEdit", "com.apple.TextEdit"),
            ("Finder", "com.apple.finder"), ("Safari", "com.apple.Safari"), ("Google Chrome", "com.google.Chrome"), ("Chrome", "com.google.Chrome"),
            ("Terminal", "com.apple.Terminal"), ("Mail", "com.apple.mail"), ("Slack", "com.tinyspeck.slackmacgap"),
        ]
        private static let windows: [(String, String)] = [
            ("Bloco de Notas", #"c:\windows\system32\notepad.exe"#), ("Notepad", #"c:\windows\system32\notepad.exe"#),
            ("Explorador de Arquivos", #"c:\windows\explorer.exe"#), ("File Explorer", #"c:\windows\explorer.exe"#),
            ("Google Chrome", #"c:\program files\google\chrome\application\chrome.exe"#), ("Chrome", #"c:\program files\google\chrome\application\chrome.exe"#),
        ]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            (system == .windows ? Self.windows : Self.mac).first { $0.1 == name || TextNormalizer.normalize($0.0) == TextNormalizer.normalize(name) }
                .map { FastPathApplication(displayName: $0.0, bundleID: $0.1) }
        }
    }

    private func engine(_ system: HostSystem = .mac) -> FastPathEngine { FastPathEngine(appResolver: Apps(system: system), system: system) }

    private func evaluate(_ text: String, on system: HostSystem = .mac, origin: RequestOrigin = .shortcut) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 0)
        return engine(system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin,
                                   soundWhileSaid: false),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private func lines(_ decision: FastPathDecision) -> [String] { decision.actions.map { (try? $0.line) ?? "?" } }

    // MARK: - A folder

    @Test("A folder opens in the file manager with no model", arguments: [
        ("abre o Finder e abre a pasta Downloads", "press opt+cmd+l"), ("open Finder and open the Downloads folder", "press opt+cmd+l"),
        ("abre o Finder e entra na pasta Documentos", "press shift+cmd+o"), ("abre o Finder e vai pra Downloads", "press opt+cmd+l"),
        ("open the Finder and go to Documents", "press shift+cmd+o"), ("Abre o Finder e abre os Downloads.", "press opt+cmd+l"),
        ("abre o Finder e depois abre a pasta Aplicativos", "press shift+cmd+a"),
    ])
    func folder(_ text: String, _ key: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local && decision.remainder == nil, "\(text): \(decision)")
        #expect(lines(decision) == [#"open "com.apple.finder""#, key], "\(text): \(lines(decision))")
    }

    @Test("On Windows the folder itself opens, in one window", arguments: [
        ("abre o Explorador de Arquivos e abre a pasta Downloads", "shell:Downloads"), ("open File Explorer and go to Documents", "shell:Personal"),
    ])
    func folderOnWindows(_ text: String, _ name: String) {
        let decision = evaluate(text, on: .windows)
        #expect(decision.route == .local && decision.actions == [.openApplication(name: name)], "\(text): \(decision)")
    }

    // MARK: - A page

    @Test("A page opens in the browser that was named", arguments: [
        ("abre o Safari e entra no gmail", "Safari", "https://mail.google.com"), ("open Safari and go to gmail", "Safari", "https://mail.google.com"),
        ("abre o Chrome e vai pro Google Maps", "Chrome", "https://maps.google.com"), ("abre o Safari e abre example.com", "Safari", "https://example.com"),
        ("abre o Chrome e pesquisa gatos", "Chrome", "https://www.google.com/search?q=gatos"),
        ("open Chrome and search for cats", "Chrome", "https://www.google.com/search?q=cats"),
        ("Abre o Safari e pesquisa receita de pão de queijo.", "Safari", "https://www.google.com/search?q=receita%20de%20p%C3%A3o%20de%20queijo"),
    ])
    func page(_ text: String, _ browser: String, _ address: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local && decision.remainder == nil, "\(text): \(decision)")
        #expect(decision.actions.first == .openApplication(name: browser), "\(text): \(lines(decision))")
        #expect(decision.actions.dropFirst().compactMap { if case let .openURL(url) = $0 { url.absoluteString } else { nil } } == [address], "\(text): \(lines(decision))")
    }

    @Test("The same on Windows")
    func pageOnWindows() {
        let decision = evaluate("abre o Chrome e pesquisa gatos", on: .windows)
        #expect(decision.route == .local && decision.actions.count == 2, "\(decision)")
    }

    // MARK: - Words to write

    @Test("The words go to a new item of the application, as they were said", arguments: [
        ("abre o Notas e escreve Olá", "Olá"), ("abre o Notas e digita bom dia", "bom dia"), ("abre o Notas e escreve ligar pro João amanhã", "ligar pro João amanhã"),
        ("abre o Notas pra mim e escreve comprar pão", "comprar pão"), ("Abre o Notas e anota comprar leite.", "comprar leite"),
        ("abre as notas e escreve que a reunião mudou pra terça", "a reunião mudou pra terça"), ("por favor abre o Notas e escreve obrigado", "obrigado"),
        ("abre o Notas e escreve: comprar pão, leite e ovos", "comprar pão, leite e ovos"), ("abre o Notas e digita teste 123", "teste 123"),
        ("abre o Notas e escreve a chave ficou na gaveta", "a chave ficou na gaveta"), ("abre o Notas, escreve feliz dia das mães", "feliz dia das mães"),
        ("open Notes and write hello", "hello"), ("open Notes and type good morning", "good morning"), ("open Notes and write call John tomorrow", "call John tomorrow"),
        ("open up Notes and write buy bread", "buy bread"), ("open Notes and write down buy milk", "buy milk"), ("Open Notes for me and type see you soon, please.", "see you soon"),
        ("open Notes and write that the meeting moved to Friday", "the meeting moved to Friday"),
        ("abre o Notas e escreve comprar papel de carta", "comprar papel de carta"), ("abre o Notas e escreve almoço com a Ana na terça", "almoço com a Ana na terça"),
        ("abre o Notas e escreve eu disse que sim", "eu disse que sim"), ("open Notes and write lunch with Ana on Friday", "lunch with Ana on Friday"),
    ])
    func written(_ text: String, _ words: String) {
        let place = engine().textPlace(in: text)
        #expect(place?.kind == .note && place?.application?.bundleID == "com.apple.Notes", "\(text): \(String(describing: place))")
        #expect(place?.content == .words(words), "\(text): \(String(describing: place?.content))")
    }

    @Test("An editor makes a document", arguments: [("abre o TextEdit e digita teste 123", "teste 123"), ("open TextEdit and type draft", "draft")])
    func editor(_ text: String, _ words: String) {
        let place = engine().textPlace(in: text)
        #expect(place?.application?.bundleID == "com.apple.TextEdit" && place?.kind == .document && place?.content == .words(words), "\(text): \(String(describing: place))")
    }

    @Test("Notepad on Windows")
    func notepad() {
        let place = engine(.windows).textPlace(in: "abre o Bloco de Notas e escreve comprar pão")
        #expect(place?.application?.displayName == "Bloco de Notas" && place?.content == .words("comprar pão"), "\(String(describing: place))")
    }

    @Test("The application named after the words, or switched to, as when it is opened", arguments: [
        ("escreve bom dia no Editor de Texto", "com.apple.TextEdit", "bom dia"), ("Escreve bom dia no Editor de Texto.", "com.apple.TextEdit", "bom dia"),
        ("por favor escreve bom dia no TextEdit, por favor", "com.apple.TextEdit", "bom dia"), ("no Editor de Texto, escreve bom dia", "com.apple.TextEdit", "bom dia"),
        ("escreve comprar pão nas notas", "com.apple.Notes", "comprar pão"), ("digita teste 123 no Notas", "com.apple.Notes", "teste 123"),
        ("write good morning in TextEdit", "com.apple.TextEdit", "good morning"), ("in TextEdit, type good morning", "com.apple.TextEdit", "good morning"), ("type see you soon into TextEdit", "com.apple.TextEdit", "see you soon"),
        ("muda para o Editor de Texto e escreve bom dia", "com.apple.TextEdit", "bom dia"), ("vai pro Notas e digita bom dia", "com.apple.Notes", "bom dia"),
        ("volta para o Notas e anota comprar leite", "com.apple.Notes", "comprar leite"), ("troca pro Editor de Texto e escreve oi", "com.apple.TextEdit", "oi"),
        ("switch to TextEdit and write good morning", "com.apple.TextEdit", "good morning"), ("go to Notes and type good morning", "com.apple.Notes", "good morning"),
        ("go back to Notes and write call John", "com.apple.Notes", "call John"),
    ])
    func namedOrSwitchedTo(_ text: String, _ bundleID: String, _ words: String) {
        let place = engine().textPlace(in: text)
        #expect(place?.application?.bundleID == bundleID && place?.isOnlyInApplication == true, "\(text): \(String(describing: place))")
        #expect(place?.content == .words(words), "\(text): \(String(describing: place?.content))")
    }

    /// The same things asked with the application at the other end: nothing is typed word for word that was to be made, placed or told apart.
    @Test("With the application named after them, what is for the model still is", arguments: forTheModel)
    func stillForTheModel(_ text: String) {
        for (opening, after) in [("abre o Notas e ", " no Notas"), ("open Notes and ", " in Notes")] where text.hasPrefix(opening) {
            let said = String(text.dropFirst(opening.count)) + after
            #expect(engine().textPlace(in: said).map { if case .words = $0.content { false } else { true } } != false,
                    "\(said): \(String(describing: engine().textPlace(in: said)))")
        }
    }

    @Test("Asked, of an application that holds no text, or with no words", arguments: [
        "você escreve bom dia no Notas?", "escreve bom dia no Mail", "escreve bom dia no Slack", "digita ls no Terminal", "escreve no Notas",
        "escreve bom dia no Notas e fecha", "escreve isso no Editor de Texto", "escreve um poema no Editor de Texto", "muda para o Mail e escreve bom dia",
        "muda o Notas e escreve bom dia", "muda para o Notas e escreve um poema",
        "escreve uma nota no Notas", "escreve um lembrete nas notas", "escreve uma carta curta no Word", "escreve sobre o mar no Notas",
        "abre o Notas e escreve sobre o mar", "muda para o Notas e escreve para a Maria", "write about the sea in Notes",
        "escreve o que está na tela no Notas", "escreve a resposta nas notas",
        "no Notas, escreve uma nota", "no Notas, escreve o que está na tela",
    ])
    func notWordForWord(_ text: String) {
        #expect(engine().textPlace(in: text).map { if case .words = $0.content { false } else { true } } != false, "\(text)")
    }

    // MARK: - What stays with the model

    /// Texts to make, texts that are somewhere, another order after, a place inside the application, words nobody types as they are.
    static let forTheModel = [
        "abre o Notas e escreve uma lista de compras", "abre o Notas e escreve um poema sobre o mar", "abre o Notas e escreve uma lista", "abre o Notas e escreve lista de compras",
        "abre o Notas e escreve receita de bolo de cenoura", "abre o Notas e escreve dicas de viagem", "abre o Notas e escreve três motivos pra viajar",
        "abre o Notas e escreve 5 ideias de presente", "abre o Notas e escreve ideias pra festa", "abre o Notas e escreve motivos pra viajar", "abre o Notas e escreve nomes de gato",
        "abre o Notas e escreve frases bonitas", "abre o Notas e escreve poema", "abre o Notas e escreve algo", "abre o Notas e escreve alguma coisa bonita",
        "abre o Notas e escreve qualquer coisa", "abre o Notas e escreve sobre o mar", "abre o Notas e escreve isso", "abre o Notas e escreve o que eu disse",
        "abre o Notas e escreve o que está na tela", "abre o Notas e escreve o resumo dessa página", "abre o Notas e escreve resumo da página", "abre o Notas e escreve meu nome",
        "abre o Notas e escreve o nome do presidente do Brasil", "abre o Notas e escreve os ingredientes do bolo", "abre o Notas e escreve quanto custa a obra",
        "abre o Notas e escreve como fazer pão", "abre o Notas e escreve por que o céu é azul", "abre o Notas e escreve quem descobriu o Brasil",
        "abre o Notas e escreve bom dia em inglês", "abre o Notas e escreve feliz natal em espanhol", "abre o Notas e escreve bom dia três vezes", "abre o Notas e escreve oi 10 vezes",
        "abre o Notas e escreve olá mundo em Python", "abre o Notas e escreve bem grande feliz natal", "abre o Notas e escreve bom dia em negrito", "abre o Notas e escreve oi em maiúsculas",
        "abre o Notas e escreve comprar pão e salva", "abre o Notas e escreve comprar pão e manda pra Ana", "abre o Notas e escreve bom dia, depois fecha",
        "abre o Notas e escreve oi e compartilha com a Ana", "abre o Notas e escreve comprar pão e abre o Safari", "abre o Notas e escreve comprar pão na lista de compras",
        "abre o Notas e escreve comprar pão na nota da reunião", "abre o Notas e escreve oi no topo", "abre o Notas e escreve oi no final da nota", "abre o Notas e escreve reunião no título",
        "abre o Notas e escreve pra Ana", "abre o Notas e escreve pro João que eu vou atrasar", "abre o Notas e escreve com letra bonita bom dia",
        "abre o Notas e escreve a senha do wifi", "abre o Notas e digita minha senha", "abre o Notas e escreve o número do meu cartão", "abre o Notas e escreve",
        "abre o Notas e escreve com a Ana, não, com a Bia", "abre as notas da reunião e escreve comprar pão", "abre a nota da reunião e escreve comprar pão",
        "abre a nota e escreve comprar pão", "abre a última nota e escreve comprar pão", "abre o Notas e apaga tudo", "abre o Notas e lê a última nota",
        "abre o Notas e procura a receita", "abre o Notas e cola", "abre o Notas e escreve em tópicos o que falta", "abre o Notas e traduz a nota",
        "abre o Mail e escreve bom dia", "abre o Mail e escreve pra Ana", "abre o Slack e escreve bom dia", "abre o Safari e escreve obrigado", "abre o Safari e digita voos para Lisboa",
        "abre o Terminal e digita ls", "abre o Terminal e roda ls", "abre o Terminal e escreve rm", "fecha o Notas e escreve oi", "abre o Finder e escreve oi",
        "open Notes and write a shopping list", "open Notes and write a poem about the sea", "open Notes and write tips for travelling", "open Notes and write three reasons to travel",
        "open Notes and write 5 gift ideas", "open Notes and write something", "open Notes and write something nice", "open Notes and write about the sea", "open Notes and write this",
        "open Notes and write what I said", "open Notes and write what is on the screen", "open Notes and write a summary of this page", "open Notes and write my name",
        "open Notes and write the name of the president", "open Notes and write how to make bread", "open Notes and write why the sky is blue", "open Notes and write who invented the radio",
        "open Notes and write good morning in Spanish", "open Notes and write hello three times", "open Notes and write hello world in Python", "open Notes and write hello in bold",
        "open Notes and write hello and save it", "open Notes and write buy bread and send it to Ana", "open Notes and write hello, then close it",
        "open Notes and write buy bread in the shopping list", "open Notes and write hello at the top", "open Notes and write my password", "open Notes and write to Ana",
        "open Notes and write names for a cat", "open Notes and write ideas for the party", "open Notes and delete everything", "open Notes and read the last note",
        "open Mail and write good morning", "open Slack and type good morning", "open Safari and type flights to Lisbon", "open Terminal and run ls", "open Terminal and type ls",
        "abre o Notas e escreve aí um poema", "abre o Notas e escreve agora um poema", "abre o Notas e escreve outro poema", "abre o Notas e escreve aqui comprar pão",
        "abre o Notas e escreve tudo que eu falar", "abre o Notas e escreve exatamente o que eu disser", "abre o Notas e digita tudo o que eu falar", "abre o Notas e escreve mais umas dicas",
        "abre o Notas e escreve oi com letras maiúsculas", "abre o Notas e escreve oi em vermelho", "abre o Notas e escreve oi em letras bem grandes", "abre o Notas e escreve oi todo em maiúsculo",
        "open Notes and write another poem", "open Notes and write everything I say", "open Notes and type exactly what I say", "open Notes and write cover letter",
        "open Notes and write thank you note", "open Notes and write up a summary", "open Notes and write out a shopping list", "open Notes and write some tips for travelling",
        "open Notes and write now a poem", "open Notes and write hello in all caps", "open Notes and write hello in big letters", "open Notes and write hello with capital letters",
        "open Notes and write hello in red",
        "open the note and write buy bread", "open the last note and write buy bread", "open the meeting notes and write buy bread",
        "abre o Finder e abre a pasta Trabalho", "abre o Finder e abre a pasta Downloads e apaga tudo", "abre o Finder e apaga a pasta Downloads", "abre o Finder e procura o contrato",
        "abre o Finder e abre o arquivo mais recente", "abre o Finder e cria uma pasta chamada Downloads", "abre o Finder e abre a pasta Downloads do pendrive",
        "abre o Finder e move o arquivo pra Downloads", "abre o Finder e abre a última pasta", "abre o Finder e vai pra casa", "abre o Finder e esvazia a lixeira",
        "open Finder and open the Work folder", "open Finder and open the Downloads folder and delete everything", "open Finder and find the contract", "open Finder and delete the Downloads folder",
        "open Finder and open the latest file", "open Finder and go to my brother's folder", "open Finder and move the file to Downloads",
        "abre o Slack e abre a pasta Downloads", "abre o Notas e abre a pasta Downloads", "abre o Notas e pesquisa gatos", "abre o Slack e pesquisa gatos",
        "abre o Chrome e pesquisa gatos e clica no primeiro", "abre o Chrome, pesquisa gatos e abre o primeiro resultado", "abre o Chrome e pesquisa", "abre o Chrome e pesquisa isso",
        "abre o Safari e entra no meu perfil", "abre o Safari e entra na minha conta", "abre o Safari e entra no banco", "abre o Safari e entra no gmail e apaga tudo",
        "abre o Safari e entra no gmail e escreve pra Ana", "abre o Safari e clica no primeiro", "abre o Safari e fecha todas as abas", "abre o Safari e compra um fone",
        "abre o Safari e entra", "abre o Safari e vai pro site do restaurante novo", "abre o Safari e faz login", "abre o Chrome e procura o contrato nessa página",
        "open Chrome and search for cats and click the first one", "open Chrome and search", "open Chrome and search for this", "open Safari and go to my profile",
        "open Safari and log in", "open Safari and go to gmail and delete everything", "open Safari and buy a headset", "open Safari and go to the bank", "open Safari and click the first one",
        "open Slack and search for cats", "open Notes and go to gmail", "open Slack and go to gmail",
    ]

    @Test("At least 150 of them, in both languages") func enough() {
        #expect(Set(Self.forTheModel).count == Self.forTheModel.count && Self.forTheModel.count >= 150, "\(Self.forTheModel.count)")
        #expect(Self.forTheModel.filter { $0.hasPrefix("open") }.count >= 50)
    }

    @Test("In doubt the model has it", arguments: forTheModel, [HostSystem.mac, .windows])
    func leftToTheModel(_ text: String, _ system: HostSystem) {
        let decision = evaluate(text, on: system)
        #expect(decision.route != .local || decision.clarification != nil, "\(text): \(lines(decision))")
        #expect(engine(system).textPlace(in: text).map { if case .words = $0.content { false } else { true } } != false, "\(text): \(String(describing: engine(system).textPlace(in: text)))")
    }

    /// Asked, told or quoted: nobody wants it done.
    @Test("Not an order", arguments: [
        "como eu abro o Finder e abro a pasta Downloads?", "por que abre o Safari e entra no gmail sozinho?", "ela abre o Notas e escreve bom dia todo dia",
        "ele falou abre o Chrome e pesquisa gatos", "how do I open Finder and open the Downloads folder?", "he said open Chrome and search for cats",
        "não abre o Notas e escreve oi", "escreve \"abre o Notas e escreve oi\"", "o que acontece se eu abrir o Safari e entrar no gmail?",
    ])
    func notAnOrder(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.route != .local, "\(text): \(lines(decision))")
        #expect(engine().textPlace(in: text).map { if case .words = $0.content { false } else { true } } != false, "\(text)")
    }
}
