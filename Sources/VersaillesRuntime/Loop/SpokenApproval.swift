import Foundation
import VersaillesCore
import VersaillesPlatform

/// What became of words said with the shortcut held over a question.
public enum HeldAnswerEnding: Hashable, Sendable {
    /// They answered it, or the question said how to answer.
    case taken
    /// They are no answer: a new request.
    case request
    /// They answer a question whose time was over: nothing is done.
    case expired
    /// The question was answered or cancelled meanwhile: they are nobody's.
    case closed
}

/// Whose spoken yes answers a question on the screen. A refusal needs none of this.
///
/// What has to be proved is that somebody in the room said it, and not this computer: a video, a call or a voice message may
/// say the same words. It is proved by a computer that played nothing during the answer, or by a microphone that shows that the
/// words came from the room. Then the words answer any question, with no name and no hand. Whoever is near can say them too.
///
/// With sound and no proof, the name before the words is enough, unless the request may have come out of the computer as well,
/// or the screen gave orders, or nobody knows what the step acts on: those wait for the proof (`QuietWatch` silences the
/// computer to have it). On a call every question waits for it: whoever is at the other end hears what is asked, and may say
/// the name on purpose. What does not count leaves the question open.
///
/// The shortcut held while they are said is as good as a click, on a call too, and only for the requests that the name is enough
/// for.
enum SpokenApproval {
    /// `measured`: what is known of who said the words; nil when nobody can tell. `mayBeFromACall`: they may be of somebody at the
    /// other end of one.
    static func counts(
        _ origin: RequestOrigin, measured: MeasuredVoice?, requestedBy speaker: RequestSpeaker,
        evaluation: SafetyEvaluation?, mayBeFromACall: Bool, words: String = "", act: ItemAct? = nil
    ) -> Bool {
        let isInTheRoom = measured?.isSomebodyNear == true
        return switch origin {
        case .typed: !isOnlyForTheRoom(evaluation)
        // The hand on the keys is as good as a click for what nobody doubts who asked for.
        case .shortcut: isInTheRoom || takesTheName(evaluation, requestedBy: speaker)
        // Some of the words were heard coming out of the computer: the name may be one of them.
        case .wakePhrase:
            isInTheRoom || measured != .loudspeaker && measured != .mixed && !mayBeFromACall && takesTheName(evaluation, requestedBy: speaker)
        case .openMicrophone: isInTheRoom && evaluation != nil && ConfirmationMatcher.isAnswerAlone(words, to: act)
        }
    }

    /// Whether the name stands for the proof that nobody has, off a call, and the hand on the keys anywhere: nobody doubts who asked, nor
    /// what for.
    static func takesTheName(_ evaluation: SafetyEvaluation?, requestedBy speaker: RequestSpeaker) -> Bool {
        speaker != .loudspeaker && speaker != .overheard && !isOnlyForTheRoom(evaluation)
    }

    /// The screen tried to give orders, or nobody knows what the step acts on.
    private static func isOnlyForTheRoom(_ evaluation: SafetyEvaluation?) -> Bool {
        evaluation.map { $0.requiresPhysicalConfirmation || !$0.voiceConfirmationAllowed } ?? false
    }

    /// Whether the word on the button approves this without saying what it approves. A deletion for good is always named.
    static func takesTheButtonsWord(_ evaluation: SafetyEvaluation?) -> Bool { !erasesForGood(evaluation) }

    /// What the pill asks for: the word on the button, or the act when that is not enough.
    static func words(evaluation: SafetyEvaluation?, terms: [String], portuguese: Bool) -> String {
        let button = portuguese ? "confirmar" : "confirm"
        if takesTheButtonsWord(evaluation) { return button }
        return example(evaluation: evaluation, voiceAllowed: true, terms: terms, portuguese: portuguese) ?? button
    }

    /// The acts the question is about, in the words an answer may name them with. The gate's own come first; a loss that
    /// can be undone has none there, and is a deletion or a closing by what the question says. At high risk nothing is
    /// added: with no terms, no voice approves it.
    static func terms(for request: ConfirmationRequest, evaluation: SafetyEvaluation?, given: [String]) -> [String] {
        if erasesForGood(evaluation) { return ["apagar"] }
        guard given.isEmpty, let evaluation, evaluation.risk != .high, evaluation.reasons.contains(.possibleDataLoss) else { return given }
        if case let .press(combo) = request.step.action {
            if combo.key == "delete" || combo.key == "forward-delete" { return ["apagar"] }
            if combo.modifiers == [.command], combo.key == "w" || combo.key == "q" { return ["fechar"] }
            // Ctrl+D on Windows, by the end of the question, which is after the name of the item.
            if ["para a Lixeira?", "to the Recycle Bin?"].contains(where: request.summary.hasSuffix) { return ["apagar"] }
        }
        let letters = String(request.summary.map { $0.isLetter ? $0 : " " })
        let acts = ConfirmationResponseEvaluator.sayingTheTerms(letters, ["apagar", "fechar"]).split(separator: " ")
        return ["apagar", "fechar"].first { acts.contains(Substring($0)) }.map { [$0] } ?? []
    }

    /// What approves the question with the shortcut held: the act ("pode mandar"), or the button's word when it has not one
    /// act with a name; nil when no words do.
    static func example(evaluation: SafetyEvaluation?, voiceAllowed: Bool, terms: [String], portuguese: Bool) -> String? {
        let acts = ["enviar": ("mandar", "send"), "pagar": ("pagar", "pay"), "apagar": ("apagar", "delete"), "fechar": ("fechar", "close")]
        let act = terms.count == 1 ? acts[terms[0]] : nil
        let words = portuguese ? act.map { "pode \($0.0)" } ?? "confirmar" : act.map { "yes, \($0.1)" } ?? "confirm"
        return ConfirmationMatcher.classify(words, evaluation: evaluation, voiceAllowed: voiceAllowed, expectedTerms: terms) == .approve
            ? words : nil
    }

    private static func erasesForGood(_ evaluation: SafetyEvaluation?) -> Bool {
        evaluation.map { !Set($0.reasons).isDisjoint(with: [.permanentDelete, .catastrophicDestruction]) } ?? false
    }
}
