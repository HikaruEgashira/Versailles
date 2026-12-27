import Foundation

/// Creates confirmation requests with a deterministic timeout and a payload-free summary.
public struct ConfirmationRequestFactory: Sendable {
    public var timeout: Duration

    public init(timeout: Duration) {
        self.timeout = timeout
    }

    /// Builds the request for one step and evaluation. Calling code creates it only for `.confirm` verdicts.
    public func makeRequest(
        step: ActionStep,
        evaluation: SafetyEvaluation,
        now: Date,
        id: UUID = UUID()
    ) -> ConfirmationRequest {
        var request = ConfirmationRequest(
            id: id,
            summary: evaluation.summary,
            risk: evaluation.risk,
            step: step,
            expiresAt: now.addingTimeInterval(timeout.safetyTimeInterval)
        )
        request.shown = evaluation.shown
        return request
    }
}

/// Reads the acts that an answer names. What an answer is worth is for `ConfirmationMatcher` and `AnswerGate` to say, and for nobody else.
public enum ConfirmationResponseEvaluator {
    /// `text` with every form or synonym of a critical term's verb written as the term: "pode mandar" says "enviar" as well
    /// as "pode enviar" does.
    public static func sayingTheTerms(_ text: String, _ terms: [String]) -> String {
        let families = terms.compactMap { term -> (term: String, verbs: Set<String>)? in
            switch SafetyTextAnalysis.normalized(term) {
            case "enviar": (term, ActionVerbs.send.union(ActionVerbs.forward))
            case "pagar": (term, ActionVerbs.pay)
            case "apagar": (term, ActionVerbs.delete.union(ActionVerbs.empty))
            case "fechar": (term, ActionVerbs.close.union(ActionVerbs.quit))
            default: nil
            }
        }
        return SafetyTextAnalysis.normalized(text).split(separator: " ").map { word in
            families.first { $0.verbs.contains(String(word)) }?.term ?? String(word)
        }.joined(separator: " ")
    }
}
