import Foundation
import VersaillesCore

/// What was said with the shortcut held waited too long for the request before it to end (``HeldSpeech/secondsInLine``): the screen is
/// another by now, and the person may have done it by hand. It is shown as it was heard, and done only after a tap or a yes.
///
/// The yes is only to the words. What they ask for still goes through the safety gate, step by step, with its own questions.
enum LateRequest {
    static func question(_ heard: String, expiresAt: Date, preferredLanguages: [String] = Locale.preferredLanguages) -> ConfirmationRequest {
        // Nothing is done by the question itself.
        let step = ActionStep(id: UUID(), action: .wait(milliseconds: 0), rationale: "ask before a late request", origin: .fastPath)
        var question = ConfirmationRequest(
            id: UUID(), summary: appText("O que você disse ficou esperando. Ainda faço?", "What you said was left waiting. Should I still do it?",
                                         preferredLanguages: preferredLanguages),
            risk: .low, step: step, expiresAt: expiresAt)
        // Drawn, and in no voice, event or report.
        question.shown = appText("Ouvi: “\(heard)”. Ficou esperando. Ainda faço?", "I heard: “\(heard)”. It was left waiting. Should I still do it?",
                                 preferredLanguages: preferredLanguages)
        return question
    }

    static func notDone(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não fiz o que ficou esperando. Se ainda quiser, fale de novo.", "I didn't do what was left waiting. If you still want it, say it again.",
                preferredLanguages: preferredLanguages)
    }
}
