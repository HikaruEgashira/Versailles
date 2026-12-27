import Foundation
import Testing
@testable import VersaillesCore
@testable import VersaillesRuntime

/// A Mac in Portuguese with the browser in front, read by the resolver of the app.
private let applications = InstalledAppsCatalog(initialApps: [
    ("Ajustes do Sistema", "com.apple.systempreferences", ["System Settings"]), ("Finder", "com.apple.finder", []), ("Safari", "com.apple.Safari", []),
    ("Safari Technology Preview", "com.apple.SafariTechnologyPreview", []), ("Mail", "com.apple.mail", []), ("Notas", "com.apple.Notes", ["Notes"]),
    ("Calculadora", "com.apple.calculator", ["Calculator"]), ("Terminal", "com.apple.Terminal", []), ("1Password", "com.1password.1password", []),
    ("Utilitário de Disco", "com.apple.DiskUtility", ["Disk Utility"]),
].map { InstalledApp(displayName: $0.0, bundleID: $0.1, path: "/System/Applications/\($0.0).app", alternateNames: $0.2) })

private func rules(_ locale: String = "pt-BR", front: String? = "com.apple.Safari") -> RequestAtAPause {
    var config = FastPathConfig.default
    config.systemFolders = FastPathConfig.macSystemFolders(home: URL(fileURLWithPath: "/Users/ana", isDirectory: true))
    let known = DefaultBrowserApplicationResolver(base: applications, defaultBrowser: { nil }, frontBundleID: { front })
    return RequestAtAPause(fastPath: FastPathEngine(config: config, appResolver: known, system: .mac),
                           applicationNames: { applications.snapshot().map(\.displayName) }, locale: locale)
}

/// What a person who calls by name waits for: the short pause, or the silence that ends any sentence.
@Suite("Requests at the short pause")
struct ShortPauseTableTests {
    @Test("what this adds to the pause runs there only with the name", arguments: [
        ("pt-BR", "abre os ajustes do sistema"), ("pt-BR", "Abre os Ajustes do Sistema."), ("pt-BR", "abre as preferências do sistema"), ("pt-BR", "abra os ajustes do sistema, por favor"),
        ("pt-BR", "abre os ajustes de som"), ("pt-BR", "Abre as configurações de som."), ("pt-BR", "abre os ajustes de bluetooth"), ("pt-BR", "abre os ajustes do teclado"),
        ("pt-BR", "abre as configurações de data e hora"), ("pt-BR", "abre as configurações de privacidade e segurança"),
        ("pt-BR", "abre a pasta downloads"), ("pt-BR", "Abre a pasta Downloads."), ("pt-BR", "abre a pasta de documentos"), ("pt-BR", "abra a pasta aplicativos"),
        ("pt-BR", "abre a pasta imagens"), ("pt-BR", "abre a pasta mesa, por favor"),
        ("pt-BR", "próxima aba"), ("pt-BR", "aba anterior"), ("pt-BR", "aumenta o volume"), ("pt-BR", "abaixa o som"), ("pt-BR", "muta o som"), ("pt-BR", "tira o som"),
        ("en-US", "open System Settings"), ("en-US", "open Sound settings"), ("en-US", "open the display settings"), ("en-US", "open the Downloads folder"),
        ("en-US", "open my Documents folder"), ("en-US", "open the Pictures folder"), ("en-US", "next tab"), ("en-US", "previous tab"), ("en-US", "turn the volume down"),
    ])
    func added(locale: String, request: String) {
        #expect(rules(locale).mayRun(request, isCalled: true))
        #expect(!rules(locale).mayRun(request, isCalled: false) && !rules(locale).mayRun(request))
    }

    /// These ran at the pause before, whoever speaks, and none may take longer.
    @Test("what ran at the pause still does", arguments: [
        ("pt-BR", "abre a calculadora"), ("pt-BR", "abre o Mail"), ("pt-BR", "abre a calculadora na direita"), ("pt-BR", "rola pra baixo"), ("pt-BR", "rola pra cima"), ("pt-BR", "vai pro topo"),
        ("pt-BR", "vai pro fim da página"), ("pt-BR", "tela cheia"), ("pt-BR", "sai da tela cheia"), ("pt-BR", "pausa"), ("pt-BR", "pausa o vídeo"), ("pt-BR", "pausa a música"),
        ("en-US", "open Finder"), ("en-US", "pause the video"), ("en-US", "scroll down"), ("en-US", "scroll to the top"), ("en-US", "full screen"),
    ])
    func asBefore(locale: String, request: String) {
        for isCalled in [true, false] { #expect(rules(locale).mayRun(request, isCalled: isCalled)) }
    }

    /// A form loses what was written in it, a song its place, and "os ajustes" may be the ones of any application.
    @Test("what has no sure way back waits for the silence", arguments: [
        ("pt-BR", "fecha essa aba"), ("pt-BR", "fecha esta aba"), ("pt-BR", "fecha a janela"), ("pt-BR", "nova aba"), ("pt-BR", "volta a página"), ("pt-BR", "volta para a página anterior"),
        ("pt-BR", "avança uma página"), ("pt-BR", "próxima música"), ("pt-BR", "música anterior"), ("pt-BR", "próximo vídeo"), ("pt-BR", "continua o vídeo"), ("pt-BR", "despausa"),
        ("pt-BR", "vai pra aba 4"), ("pt-BR", "vai pra última aba"), ("pt-BR", "terceira aba"), ("pt-BR", "fecha o Mail"),
        ("pt-BR", "abre o utilitário de disco"), ("pt-BR", "abre os ajustes"), ("pt-BR", "abre os ajustes só"), ("pt-BR", "abre as configurações"), ("pt-BR", "abre os ajustes do sistema na direita"),
        ("en-US", "close this tab"), ("en-US", "go back a page"), ("en-US", "next song"), ("en-US", "resume the video"), ("en-US", "open the settings"), ("en-US", "open System"),
    ])
    func hasNoWayBack(locale: String, request: String) { #expect(!rules(locale).mayRun(request, isCalled: true)) }

    @Test("what may go on, is asked about or needs the screen waits for the silence", arguments: [
        // Half a name, and names that others go on from.
        "abre", "abre os", "abre os ajustes de", "abre os ajustes do", "abre o Safari", "abre a pasta", "abre a pasta de", "abre a pasta downloads do",
        "abre a pasta downloads e", "abre a pasta downloads,", "abre os ajustes de som e",
        // Not one of the known, or not known to be whole.
        "abre a pasta trabalho", "abre os ajustes do Safari", "abre os ajustes de foguete", "abre uma pasta nova", "abre o Terminal",
        // Asked back, denied, taken back.
        "abre os ajustes de som?", "não abre os ajustes", "abre a pasta downloads não", "não fecha essa aba", "abre os ajustes, não",
        // Only the screen tells what these are.
        "clica em caneca azul", "clica em enviar", "aba do Gmail", "vai pra aba do Gmail", "fecha a aba do YouTube",
        // They may be the start of something else.
        "volta", "avança", "volta dez", "fecha a aba", "próxima", "anterior", "vai pra aba", "vai pra aba 20", "muta", "toca", "toca a música",
        "aumenta", "aumenta o volume em", "aumenta o volume em 20", "coloca legenda",
        // Words to write, and what is not taken back.
        "escreve comprar pão e leite", "escreve", "manda um oi pra Ana", "apaga essa pasta", "fecha a janela", "fecha o Safari", "fecha todas as abas",
        "atualiza a página", "abre o 1Password", "cancela", "sim", "compra",
    ])
    func waits(request: String) { #expect(!rules().mayRun(request, isCalled: true)) }

    @Test("what may go on waits for the silence, in English", arguments: [
        "open the", "open the settings for", "open the work folder", "go back", "go back to", "go forward", "close the tab", "close the window",
        "click buy now", "send it", "type hello", "play the song", "mute", "turn the volume", "don't close this tab", "open Safari settings",
    ])
    func waitsInEnglish(request: String) { #expect(!rules("en-US").mayRun(request, isCalled: true)) }

    /// An application installed here may have a longer name.
    @Test func aNameThatAnotherGoesOnFromWaits() {
        let more = InstalledAppsCatalog(initialApps: applications.snapshot() + [
            InstalledApp(displayName: "Ajustes de Som Pro", bundleID: "dev.test.som", path: "/Applications/Ajustes de Som Pro.app"),
            InstalledApp(displayName: "Pasta Downloads Limpa", bundleID: "dev.test.pasta", path: "/Applications/Pasta Downloads Limpa.app"),
        ])
        let rules = RequestAtAPause(fastPath: FastPathEngine(appResolver: more, system: .mac), applicationNames: { more.snapshot().map(\.displayName) }, locale: "pt-BR")
        #expect(!rules.mayRun("abre os ajustes de som", isCalled: true))
        #expect(!rules.mayRun("abre a pasta downloads", isCalled: true))
        #expect(rules.mayRun("abre os ajustes de bluetooth", isCalled: true))
    }

    /// Whole, as if nothing had run.
    private static func taken(_ sentence: String) -> RequestAtAPause.Rest { .instead(sentence) }

    @Test("another request leaves what ran, and anything else takes it back", arguments: [
        ("abre a pasta downloads", "abre a pasta downloads e apaga tudo", RequestAtAPause.Rest.request("e apaga tudo", continues: false)),
        ("abre a pasta downloads", "Abre a pasta Downloads e abre o Mail.", .request("e abre o Mail.", continues: false)),
        ("abre a pasta downloads", "abre a pasta downloads, por favor", .nothing),
        ("Abre a pasta downloads.", "Abra a pasta Downloads", .nothing),
        ("abre a pasta downloads", "abre a pasta", .nothing),
        ("abre a pasta downloads", "abre a pasta downloads do servidor", taken("abre a pasta downloads do servidor")),
        ("abre a pasta downloads", "abre a pasta downloads e a pasta documentos", taken("abre a pasta downloads e a pasta documentos")),
        ("abre a pasta downloads", "não abre a pasta downloads", taken("não abre a pasta downloads")),
        ("abre a pasta downloads", "abre a planilha downloads", taken("abre a planilha downloads")),
        ("abre os ajustes do sistema", "abre os ajustes do sistema e fecha o Mail", .request("e fecha o Mail", continues: false)),
        ("abre os ajustes de som", "abre os ajustes de som e áudio", .nothing),
        ("abre os ajustes de som", "abre os ajustes de som do Spotify", taken("abre os ajustes de som do Spotify")),
        ("abre os ajustes de som", "abre os ajustes de som e aumenta o volume", .request("e aumenta o volume", continues: false)),
        ("aumenta o volume", "aumenta o volume da música", .nothing),
        ("aumenta o volume", "aumenta o volume, pausa a música", .request("pausa a música", continues: false)),
        ("aumenta o volume", "aumenta o volume em 5", taken("aumenta o volume em 5")),
        ("aumenta o volume", "aumenta o volume, para 80", taken("aumenta o volume, para 80")),
        ("aumenta o volume", "aumenta o volume bastante", taken("aumenta o volume bastante")),
        ("aumenta o volume", "aumenta o volume, não", taken("aumenta o volume, não")),
        ("aumenta o volume", "aumenta o volume só se der", taken("aumenta o volume só se der")),
        ("próxima aba", "próxima aba, próxima aba", .request("próxima aba", continues: false)),
        ("próxima aba", "próxima aba e fecha essa aba", .request("e fecha essa aba", continues: false)),
        ("próxima aba", "próxima aba cancela", taken("próxima aba cancela")),
    ])
    func wentOn(done: String, sentence: String, rest: RequestAtAPause.Rest) {
        #expect(rules().mayRun(done, isCalled: true))
        #expect(rules().rest(of: done, in: sentence) == rest)
    }

    @Test("the same in English", arguments: [
        ("open the Downloads folder", "open the Downloads folder and delete everything", RequestAtAPause.Rest.request("and delete everything", continues: false)),
        ("open Sound settings", "open Sound settings, then close Mail", .request("then close Mail", continues: false)),
        ("next tab", "next tab, please", .nothing),
        ("next tab", "next tab and the other one", taken("next tab and the other one")),
        ("turn the volume down", "turn the volume down by 5 percent", taken("turn the volume down by 5 percent")),
        ("open the Downloads folder", "open the Downloads folder never mind", taken("open the Downloads folder never mind")),
    ])
    func wentOnInEnglish(done: String, sentence: String, rest: RequestAtAPause.Rest) {
        #expect(rules("en-US").mayRun(done, isCalled: true))
        #expect(rules("en-US").rest(of: done, in: sentence) == rest)
    }

    /// The folder did not come, and what is said next would land in another window.
    @Test func aFolderThatDidNotOpenIsAskedForAgain() {
        #expect(rules().rest(of: "abre a pasta downloads", in: "abre a pasta downloads e apaga tudo", opened: false)
            == .request("abre a pasta downloads e apaga tudo", continues: false))
    }

    /// While the person still speaks, only what already ran there does: these change the sound, close or go away from the page.
    @Test("nothing new runs in the middle of the voice", arguments: [
        "abre a pasta downloads e abre o", "abre os ajustes de som e abre o", "aumenta o volume e abre o", "fecha essa aba e abre o", "volta a página e abre o",
        "próxima aba e abre o", "próxima música e abre o",
    ])
    func stillBeingSaid(said: String) { #expect(rules().mayRunAlready(in: said, after: []) == nil) }

    // MARK: The clock

    private func firstStep(after request: String, early: Bool) async -> Duration? {
        let rules = rules()
        let mayRun: (@Sendable (String, Bool) -> Bool)? = early ? { @Sendable in rules.mayRun($0, isCalled: $1) } : nil
        let room = Room(voice: 0.12, soundPlaying: { false }, mayRunAtAPause: mayRun, sound: Room.fan(0.002))
        room.finalOnNextFrame = true
        await room.open()
        let end = room.say("Versailles " + request, at: .seconds(4))
        let calls = await room.live(until: end + .seconds(5))
        await room.listener.shutdown()
        #expect(calls.map(\.call.request) == [request], "\(room.story)")
        return calls.first.map { $0.at - end }
    }

    @Test("from the last word to the first step", arguments: [
        ("abre a calculadora", true), ("pause the video", true), ("rola pra baixo", true), ("vai pro topo", true), ("tela cheia", true),
        ("abre a calculadora na direita", true), ("abre os ajustes do sistema", true), ("abre os ajustes de som", true),
        ("abre a pasta downloads", true), ("próxima aba", true), ("aumenta o volume", true), ("muta o som", true), ("fecha essa aba", false), ("próxima música", false),
        ("clica em caneca azul", false), ("escreve comprar pão e leite", false),
    ])
    func theClock(request: String, isEarly: Bool) async throws {
        let now = try #require(await firstStep(after: request, early: true)), silence = try #require(await firstStep(after: request, early: false))
        print("CLOCK \(request): \(now) (silence: \(silence))")
        if isEarly {
            #expect(now <= .milliseconds(340) && silence - now >= .milliseconds(240), "\(now), \(silence)")
        } else {
            #expect(now <= silence && silence - now <= Room.step)
        }
    }

    @Test("no word is lost, whatever the pause", arguments: [200, 320, 440], [
        "abre a pasta downloads | e apaga tudo", "abre os ajustes de som | do Spotify", "clica em caneca azul | escuro", "abre o Terminal | na direita", "próxima aba | do YouTube",
        "aumenta o volume | da música", "abre a pasta | downloads", "escreve comprar pão | e leite",
        "abre os ajustes do sistema | e abre o Mail", "abre as configurações de teclado | e abre o Mail",
    ])
    func noWordIsLost(length: Int, sentence: String) async {
        let rules = rules()
        let room = Room(voice: 0.12, soundPlaying: { false }, mayRunAtAPause: { rules.mayRun($0, isCalled: $1) }, sound: Room.fan(0.002))
        room.finalOnNextFrame = true
        await room.open()
        let end = room.say("Versailles " + sentence.replacing("|", with: "\(length)"), at: .seconds(4))
        let calls = await room.live(until: end + .seconds(5)).map(\.call)
        await room.listener.shutdown()
        #expect(calls.last?.request == sentence.replacing(" |", with: ""), "\(room.story)")
        #expect(calls.count == 1 || calls.count == 2 && calls[1].goesOnWith == calls[0].request && rules.mayRun(calls[0].request ?? "", isCalled: true), "\(calls.map(\.request))")
    }
}
