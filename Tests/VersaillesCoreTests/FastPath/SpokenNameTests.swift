import Testing
@testable import VersaillesCore

/// The name said "ver-SIGH", as in French and in English, and how recognizers write it.
@Suite("The name as it is said")
struct SpokenNameTests {
    @Test(arguments: ["versai", "varasai", "varisai", "versay", "versigh", "versaie", "bercalhes", "bersalhes", "bercalles", "berssiles", "versiles"])
    func isTheName(word: String) { #expect(SpokenName.likeness(of: word) == .whole) }

    @Test(arguments: ["verasi", "vereci", "versi", "versais", "versides", "bersides", "versei", "versey", "versy", "rsay", "msay", "rsalles", "dersalles", "dersides", "derssilles", "versage", "versages", "versares"])
    func mayBeTheName(word: String) { #expect(SpokenName.likeness(of: word) == .loose) }

    @Test(arguments: [
        "versao", "versa", "verso", "versos", "varias", "varios", "verse", "verses", "version", "versus", "versatil", "vassoura", "vera", "veras", "verei",
        "versace", "various", "very", "varsity", "vercel", "vasari", "virus", "universal", "conversa", "busy", "bercy", "barsi", "warsi", "vercy", "darcy", "bersai", "bersay", "mersai", "worsigh", "mercy", "percy", "farsi", "thursday",
        "theresa", "essay", "barcelos", "barcelona", "versiculo", "parcela", "besides", "versal", "essai", "ensaio", "ensaie", "mersey", "nersa", "deserto", "dersa", "mensal", "mensagem", "hearsay", "desaires", "bares", "varais", "marceles", "sai", "vai", "sair", "virar", "",
    ])
    func isAnotherWord(word: String) { #expect(SpokenName.likeness(of: word) == nil) }

    @Test(arguments: ["there's i", "there is i", "ver sai", "ve sai", "ver sigh", "verse i", "verse eye", "verse side", "verse sign", "first eye", "first sigh"])
    func isTheNameInPieces(words: String) { #expect(SpokenName.likeness(ofSplit: words.split(separator: " ").map(String.init)) != nil) }

    @Test(arguments: [
        "bars i", "wars i", "virus i", "theirs i", "versus i", "bar sai", "vir sai", "there's eye", "there i", "there's a", "there is a", "vera sai", "ver se", "ver se ai", "vai sai", "very i", "versao i", "there's ice", "where is i", "is i", "i", "that's i", "first i", "first side", "for sales", "first sales", "thus i", "their side", "ver se sai", "ver sair", "ve se sai", "ve se", "ver ai", "ve ai", "vai sair",
    ])
    func isSomethingElseInPieces(words: String) { #expect(SpokenName.likeness(ofSplit: words.split(separator: " ").map(String.init)) == nil) }

    @Test(arguments: ["open YouTube", "go to Gmail", "next song", "take a screenshot", "mute", "abre o Safari", "nova aba", "me mostra as fotos", "what time is it?"])
    func isAClearOrder(text: String) { #expect(CalledByName.isClearOrder(text)) }

    /// "I" may go on with a verb, so the order needs a pause before it; what is no verb of "I" does not.
    @Test func whatFollowsIIsAnOrderAfterAPause() {
        for text in ["open YouTube", "close this tab", "go back"] {
            #expect(CalledByName.isClearOrder(text, after: .subject, paused: true))
            #expect(!CalledByName.isClearOrder(text, after: .subject, paused: false), "\(text)")
            #expect(CalledByName.isClearOrder(text, after: .thing, paused: false) && CalledByName.isClearOrder(text, after: .loose, paused: false))
        }
        for text in ["next song", "full screen", "what time is it?"] { #expect(CalledByName.isClearOrder(text, after: .subject, paused: false), "\(text)") }
        for text in ["close it slowly", "close your eyes"] { #expect(!CalledByName.isClearOrder(text, after: .thing, paused: true), "\(text)") }
    }

    @Test(arguments: ["on the table", "wrote last night", "nova do app", "daí", "think so", "abre às nove", "é lindo", "was there", "what a place"])
    func isNoClearOrder(text: String) { #expect(!CalledByName.isClearOrder(text)) }
}

/// "Claude" written as "cloud" by a recognizer that was sure of it.
@Suite("Claude heard as cloud")
struct ClaudeNameTests {
    @Test(arguments: [
        ("abre o cloud", "abre o Claude"), ("Abra o cloud.", "Abra o Claude."), ("roda o cloud", "roda o Claude"),
        ("inicia o cloud", "inicia o Claude"), ("chama o Cloud", "chama o Claude"), ("Abre cloud.", "Abre Claude."),
        ("Vai no terminal e abre o cloud.", "Vai no terminal e abre o Claude."), ("abre o terminal e roda o cloud", "abre o terminal e roda o Claude"),
        ("agora abre o cloud code", "agora abre o Claude Code"), ("abre o cloud no terminal", "abre o Claude no terminal"),
        ("fecha o cloud code", "fecha o Claude Code"), ("Cloud Code.", "Claude Code."), ("abre o cloud code na direita", "abre o Claude Code na direita"),
        ("fecha o cloud", "fecha o Claude"), ("fecha o cloud.", "fecha o Claude."), ("Fecha o Claudy", "Fecha o Claude"),
        ("encerra o cloud", "encerra o Claude"), ("close cloud", "close Claude"), ("quit cloud.", "quit Claude."),
        ("abre o Claudê", "abre o Claude"), ("fecha o Claudê", "fecha o Claude"), ("Claudê Code.", "Claude Code."),
    ])
    func isTheName(heard: String, written: String) { #expect(ClaudeName.restored(in: heard, terminalInFront: false) == written) }

    @Test(arguments: [
        "abre o Google Cloud", "abre o iCloud", "abre o Cloud Storage", "abre o SoundCloud", "abre o Creative Cloud", "abre o cloud storage",
        "salva na cloud", "it is in the cloud", "abre a cloud", "anota: abre o cloud", "manda uma mensagem dizendo abre o cloud",
        "escreve que o cloud code caiu", "o cloud code é bom", "abre o Cláudio", "abre o cloudflare", "abre o cloud do google",
        "pesquisa google cloud", "cloud", "abre o cloud e o Safari",
        "fecha o iCloud", "fecha o Google Cloud", "fecha o cloud do google", "fecha o cloud storage", "fecha o Cloudflare",
    ])
    func isLeftAlone(heard: String) {
        #expect(ClaudeName.restored(in: heard, terminalInFront: false) == heard)
        #expect(ClaudeName.restored(in: heard, terminalInFront: true) == heard)
    }

    @Test func typingItIsTheNameOnlyWithATerminalInFront() {
        for (heard, written) in [("digita cloud", "digita Claude"), ("Digite cloud.", "Digite Claude."), ("escreve cloud code", "escreve Claude Code"),
                                 ("Digita Claudê.", "Digita Claude.")] {
            #expect(ClaudeName.restored(in: heard, terminalInFront: true) == written)
            #expect(ClaudeName.restored(in: heard, terminalInFront: false) == heard)
        }
        #expect(ClaudeName.restored(in: "no terminal, digita cloud", terminalInFront: false) == "no terminal, digita Claude")
        #expect(ClaudeName.restored(in: "escreve cloud storage", terminalInFront: true) == "escreve cloud storage")
    }
}

/// What the owner's own record has (28/12): "Digita Cloud e da Ender.", "Digita Claudy.", "abre o cloud.".
@Suite("The words of a command as his record has them")
struct OwnerRecordTests {
    @Test func theThreeSpellingsAreTheName() {
        #expect(ClaudeName.restored(in: "Digita Claudy.", terminalInFront: true) == "Digita Claude.")
        #expect(ClaudeName.restored(in: "abre o cloud.", terminalInFront: false) == "abre o Claude.")
        #expect(ClaudeName.restored(in: EnterKey.restored(in: "Digita Cloud e da Ender."), terminalInFront: true) == "Digita Claude e dá Enter.")
    }

    @Test(arguments: [
        ("Digita Claude e da Ender.", "Digita Claude e dá Enter."), ("da Ender", "dá Enter"), ("Aperta Ender.", "Aperta Enter."),
        ("agora dá o Ender", "agora dá o Enter"), ("escreve ls e da Ender", "escreve ls e dá Enter"),
    ])
    func enterIsTheKeyWhereItIsAskedFor(heard: String, written: String) { #expect(EnterKey.restored(in: heard) == written) }

    @Test(arguments: [
        "o livro é da Ender", "escreve que o livro é da Ender", "abre o jogo da Ender", "da Ender para o João", "Ender", "dá enter",
        "manda uma mensagem: aperta Ender amanhã",
    ])
    func enderElsewhereStays(heard: String) { #expect(EnterKey.restored(in: heard) == heard) }
}
