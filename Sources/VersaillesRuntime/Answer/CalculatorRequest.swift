import Foundation
import VersaillesCore

/// "abre a calculadora e calcula 90 vezes 52", "quanto é 12 mais 7 na calculadora": the calculator is asked for by
/// name, so the sum is typed there, with no model. A sum the reader does not take whole stays with the model. It is done
/// when the display shows the result; with another number there, or none, the model goes on from that screen.
struct CalculatorRequest: Equatable {
    /// The name the person used, which the catalog resolves like in "abre X".
    let appName: String
    /// What goes on the keyboard: "90*52=".
    let keys: String
    /// The result as a display may write it. Nil for one that a display would cut, which nobody can check.
    let results: Set<String>?
    /// "… e me diz quanto é": what to say once the display shows it. Nil when only the sum was asked for.
    var told: String?

    /// On the steps of such a request.
    static let rationale = "sum on the calculator"
    static let unseenNote = "The sum was typed on the calculator, and its display does not show the result. Look at what it shows now, and only then finish what was asked."

    private static let asking =
        #"(?:calcula|calcule|calcular|faz a conta de|faca a conta de|quanto e|quanto da|calculate|compute|what is|how much is|"# + doing + ")"
    /// Said of anything else too: only with a result that can be checked.
    private static let doing = "faz|faca|fazer|do"
    private static let calculator = #"(calculadora|calculator)"#
    /// "abre a calculadora e …"
    private static let opening = #"^(?:abre|abra|abrir|open)(?: a| o| the)? "# + calculator
        + #"[,.]?(?: e| and)?(?: depois| entao| then)? "# + asking + #" (.+?)(?: n[ao] (?:calculadora|calculator))?$"#
    /// "… na calculadora"
    private static let placing = "^" + asking + #" (.+?) (?:na|no|in the|on the) "# + calculator + "$"
    /// "… e me diz quanto é", "…, quanto dá?", "… and tell me the result": at the end of the request.
    private static let telling = #"[,.]?(?: e| and)?(?: depois| entao| then)? (?:(?:me )?(?:diz|diga|fala|fale)(?: me)? (?:quanto (?:e|da|deu)|(?:qual (?:e|da) )?o resultado)"#
        + #"|quanto (?:e|da|deu)|tell me (?:the result|the answer|how much (?:that|it) is|what it is)|how much is (?:that|it))$"#
    private static let leadIns = #"^(?:(?:versailles|por favor|pode|please)[,]? )+"#

    static func read(_ request: String, locale: String) -> CalculatorRequest? {
        let whole = plain(request), text = whole.replacing(pattern: telling, with: ""), isToTell = text != whole
        let name: String, sum: String
        if let found = groups(opening, in: text) {
            (name, sum) = (found[0], found[1])
        } else if let found = groups(placing, in: text) {
            (sum, name) = (found[0], found[1])
        } else {
            return nil
        }
        guard let answer = SpokenArithmetic.answer("calcula " + sum, locale: locale), let keys = answer.keys else { return nil }
        let results = SeenDone.written(answer.value.value), isOnlyDone = text.has(pattern: #"\b(?:"# + doing + #")\b(?! a conta de )"#)
        // "Faz quanto é…" is not this; and what is to be told has to be seen on the display first.
        guard !isOnlyDone || results != nil && !sum.has(pattern: #"\b(?:quanto|how|what)\b"#), !isToTell || results != nil else { return nil }
        return CalculatorRequest(appName: name.capitalized, keys: keys, results: results, told: isToTell ? answer.text : nil)
    }

    /// `request` with no accents, no marks at its ends and none of the words of courtesy before it.
    static func plain(_ request: String) -> String {
        request
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .?!").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(pattern: leadIns, with: "")
    }

    /// The two captured groups of `pattern`, or nil.
    static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let expression = CompiledPatterns.expression(pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges == 3 else { return nil }
        let found = (1...2).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        return found.count == 2 ? found : nil
    }

    /// The calculator is emptied first, so that a sum left half typed does not join this one. A shortcut also makes the
    /// loop wait for the opened app to be in front before anything is typed.
    var actions: [Action] {
        let clear = (try? KeyCombo(key: "escape")).map(Action.press)
        return [.openApplication(name: appName)] + (clear.map { [$0] } ?? []) + [.typeText(text: keys, into: .focused)]
    }
}
