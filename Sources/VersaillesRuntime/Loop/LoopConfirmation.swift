import Foundation
import VersaillesCore

/// How a spoken utterance is classified while a confirmation request is pending.
public enum ConfirmationUtteranceClassification: Hashable, Sendable {
    /// All of it approves. Whether it counts is for `AnswerGate` to say.
    case approve
    /// User explicitly declined, cancelled, or asked to stop or to wait, whatever else they said with it ("sim, mas não").
    case reject
    /// Said back to somebody ("ok"): it approves nothing, and is no request to take the place of the question either.
    case nonAuthorizingAffirmative
    /// Unrelated new command or request that should barge in and cancel the active turn.
    case bargeIn
}

/// Classifies the words said to a question, by the words alone: who said them, when, and over what is asked by `AnswerGate`.
public enum ConfirmationMatcher: Sendable {
    /// Any of them approves any question, a deletion for good included: where nothing played, a "sim" is enough.
    private static let approvalPhrases: Set<String> = {
        var phrases: Set<String> = [
            "sim", "pode", "pode sim", "sim pode", "confirma", "confirmo", "confirmado", "confirmar", "pode confirmar", "sim confirmar", "sim confirma",
            "sim confirmo", "aprovo", "aprovado", "autorizo", "autorizado", "yes", "yes confirm", "confirm", "confirmed", "approve", "approved",
            "allow", "allowed", "go ahead", "proceed",
        ]
        #if os(Windows)
        phrases.formUnion(["confirmo sim", "eu confirmo", "sim eu confirmo"])
        #endif
        return phrases
    }()

    private static let rejectionPhrases: Set<String> = [
        "nao", "nao pode", "cancela", "cancelar", "cancele", "recuso", "recusar",
        "para", "pare", "parar", "interrompe", "interrompa", "no", "do not", "don t",
        "cancel", "stop", "reject", "rejected",
    ]

    /// What makes a no of a sentence that begins as a yes.
    private static let takesBack: Set<String> = [
        "nao", "nunca", "cancela", "cancelar", "cancele", "pare", "parar", "espera", "espere", "esperar", "pera", "perai", "calma", "aguarda", "segura",
        "deixa", "esquece", "not", "don", "dont", "never", "cancel", "stop", "wait", "hold", "forget", "nevermind",
    ]
    /// The same, and only as the last word: "manda para a Ana" and "clica no botão" have them in the middle.
    private static let takesBackAtTheEnd: Set<String> = ["para", "no"]
    /// Longer, it is no answer: it may be about anything.
    private static let longestAnswer = 8
    private static let acts = ["enviar", "pagar", "apagar", "fechar"]
    /// What a refusal points at with the act: "não apaga isso aí não".
    private static let pointed: Set<String> = ["isso", "esse", "essa", "este", "esta", "ele", "ela", "o", "a", "ai", "it", "that", "this", "one"]

    public static func classify(_ text: String, expectedTerms: [String]) -> ConfirmationUtteranceClassification {
        let words = normalize(text)
        guard !words.isEmpty else { return .bargeIn }
        if isRefusal(text) { return .reject }
        // Said back to somebody, it is no request either: it must not take the place of the question.
        if ["ok", "okay"].contains(words) { return .nonAuthorizingAffirmative }
        // The whole of it, and nothing more: a compound sentence is a new command, never an approval of the old pending action.
        return approvalPhrases.contains(words) || approves(words, naming: expectedTerms) ? .approve : .bargeIn
    }

    /// The same, when the question is about an item: what it asks to do, said back, answers it too.
    static func classify(_ text: String, to act: ItemAct?, expectedTerms: [String]) -> ConfirmationUtteranceClassification {
        let asSaid = classify(text, expectedTerms: expectedTerms)
        guard asSaid != .approve, asSaid != .reject, let answer = act?.answer(in: text) else { return asSaid }
        return classify(answer, expectedTerms: expectedTerms)
    }

    static func isAnswer(_ text: String, to act: ItemAct?) -> Bool { isAnswer(text) || act?.answer(in: text) != nil }

    static func isAnswerAlone(_ text: String, to act: ItemAct?) -> Bool {
        let worth = act?.answer(in: text)
        // "Pode responder" names an act of any question that sends something: to this one, it is worth what `act` makes of it.
        if act?.isAsked == true, let worth { return isAnswerAlone(worth) }
        return isAnswerAlone(text) || worth.map { isAnswerAlone($0) } == true
    }

    /// Whether `text` can only be an answer to a question: an approval, alone or naming what is approved ("pode mandar"), or a
    /// refusal. What it answers, if anything, is `classify`'s to say.
    public static func isAnswer(_ text: String) -> Bool {
        let words = normalize(text)
        return approvalPhrases.contains(words) || rejectionPhrases.contains(words) || namesItsAct(words) || isAYesTakenBack(words)
    }

    /// The same for words said without the name and without the shortcut. A question is somebody asking ("Confirma?", "Pode mandar?"),
    /// unless it refuses: a "não" does nothing.
    static func isAnswerAlone(_ text: String) -> Bool { isRefusal(text) || isAnswer(text) && !asks(text) }

    /// The recognizer writes the mark when the voice goes up at the end.
    static func asks(_ text: String) -> Bool { text.contains { "?\u{FF1F}".contains($0) } }

    /// "Não", "espera", "deixa pra lá", "não apaga não", "sim, mas não": who says it does not want what is asked, or not yet. Between a
    /// refusal and an approval, it is a refusal.
    static func isRefusal(_ text: String) -> Bool {
        let words = normalize(text)
        return rejectionPhrases.contains(words) || isAYesTakenBack(words) || RequestRefusal.isRefusal(text) || refusesItsAct(words)
    }

    /// "Sim", "pode mandar", "sim, para a Ana": it agrees to something, whatever else it says.
    static func beginsAsAYes(_ text: String) -> Bool {
        let words = normalize(text) + " "
        return !isRefusal(text) && (approvalPhrases.contains { words.hasPrefix($0 + " ") } || isAnswer(text))
    }

    /// What is asked for in `text` after the answers it opens with: "abre o Safari" of "pode apagar, e abre o Safari", and nothing of "sim, pode
    /// apagar" and "pode apagar, por favor". Nil when it opens with none, or goes on to say what it would approve ("pode apagar, mas só o de
    /// ontem"). A refusal with more is read whole: "não, o de ontem".
    static func afterTheAnswer(in text: String, to act: ItemAct?) -> String? {
        let whole = Courtesy.without(text, isWhole: true)
        if isAnswer(whole, to: act) || ["ok", "okay"].contains(normalize(whole)) { return "" }
        let words = text.split { !$0.isLetter && !$0.isNumber }
        for count in stride(from: min(words.count - 1, longestAnswer), to: 0, by: -1) {
            let answer = String(text[..<words[count - 1].endIndex])
            guard isAnswer(answer, to: act), !isRefusal(answer) else { continue }
            let pause = text[words[count - 1].endIndex..<words[count].startIndex].contains { ",;:.!?\u{2026}".contains($0) }
            let more = words[count...].drop { joiners.contains(normalize(String($0))) }
            // "Pode apagar o arquivo" is all one sentence. "Sim" is never the beginning of an order.
            guard pause || more.count < words.count - count || ["sim", "yes"].contains(normalize(answer)) else { continue }
            guard let first = more.first else { return "" }
            guard !limits.contains(normalize(String(first))) else { return nil }
            let rest = String(text[first.startIndex...])
            return afterTheAnswer(in: rest, to: act) ?? rest
        }
        return nil
    }

    private static let joiners: Set<String> = ["e", "and", "depois", "entao", "ai", "then"]
    private static let limits: Set<String> = ["mas", "so", "apenas", "somente", "menos", "exceto", "but", "only", "just", "except"]

    /// "Não. Versailles, sim": what refuses in `text` before `answer`, which was said after the name. In one breath, it is a no.
    static func refusal(before answer: String, in text: String) -> String? {
        guard let place = text.range(of: answer, options: .backwards) else { return nil }
        return text[..<place.lowerBound].split { ",;.!?:\u{2026}\n".contains($0) }.map(String.init).first(where: isRefusal)
    }

    /// "Não, espera aí", "cancela isso aí": whatever else they say, no yes said just before them is sure.
    static func opensWithARefusal(_ text: String) -> Bool {
        let words = normalize(text) + " "
        return rejectionPhrases.contains { words.hasPrefix($0 + " ") }
    }

    /// "Sim, mas não", "pode… espera": who says both does not approve.
    private static func isAYesTakenBack(_ words: String) -> Bool {
        let said = words.split(separator: " ").map(String.init)
        guard said.count > 1, said.count <= longestAnswer, let last = said.last,
              approvalPhrases.contains(where: { (words + " ").hasPrefix($0 + " ") }) || ["ok", "okay"].contains(said[0]) else { return false }
        return !takesBack.isDisjoint(with: said.dropFirst()) || takesBackAtTheEnd.contains(last)
    }

    /// "pode mandar", "yes, send".
    private static func namesItsAct(_ words: String) -> Bool { acts.contains { approves(words, naming: [$0], first: true) } }

    /// "não apaga não", "manda não": without the act, only the no is left.
    private static func refusesItsAct(_ words: String) -> Bool {
        let said = ConfirmationResponseEvaluator.sayingTheTerms(words, acts).split(separator: " ").map(String.init)
        guard !Set(acts).isDisjoint(with: said) else { return false }
        return RequestRefusal.isRefusal(said.filter { !acts.contains($0) && !pointed.contains($0) }.joined(separator: " "))
    }

    /// An approval that also says what it approves, exactly the acts the question is about. `first`: only with the approval before them.
    private static func approves(_ words: String, naming terms: [String], first: Bool = false) -> Bool {
        let named = terms.map(normalize).filter { !$0.isEmpty }.joined(separator: " ")
        guard !named.isEmpty else { return false }
        let said = ConfirmationResponseEvaluator.sayingTheTerms(words, terms)
        return approvalPhrases.contains { said == "\($0) \(named)" || !first && said == "\(named) \($0)" }
    }

    private static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        let words = String(cleaned).split(whereSeparator: \.isWhitespace)
        #if os(Windows)
        // "Confirmo, confirmo": said again by who was not heard.
        return words.reduce(into: [Substring]()) { said, word in if said.last != word { said.append(word) } }.joined(separator: " ")
        #else
        return words.joined(separator: " ")
        #endif
    }
}
