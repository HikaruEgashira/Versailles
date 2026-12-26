import Foundation
import VersaillesCore

/// Why a yes to the question on the screen did not count. The pill says it each time, with what to say instead.
enum AnswerSetAside: String, Hashable, Sendable, CaseIterable {
    /// It came out of this computer.
    case loudspeaker
    /// It was said before there was a question.
    case saidBeforeTheQuestion
    /// "Sim" to somebody else, or "confirmar" where the act has to be said.
    case notTheWords
    /// Sound is playing: after the name, it counts.
    case needsTheName
    /// Sound was playing, and now is not.
    case saidOverSound
    /// Sound is playing, only the room counts, and the output has no volume the app can lower.
    case mayBeTheComputer
    /// Somebody is on a call, whose sound is left alone, and only the room counts, whatever is asked.
    case mayBeTheCall
    /// The system does not say whether sound plays: there is nothing to mute, and a hand on the keys is a proof.
    case cannotTell

    /// Whether somebody may be there, trying to answer: a video does not keep the question open.
    var isSomebodyTrying: Bool { self != .loudspeaker }

    /// One line. `words`: what answers the question. `name`: what the app is called by.
    func line(saying words: String, name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let portuguese = SpokenMessages.isPortuguese(preferredLanguages)
        return switch self {
        case .loudspeaker: portuguese ? "Isso saiu do computador. Diga você: “\(words)”" : "That came from the computer. Say “\(words)” yourself"
        case .saidBeforeTheQuestion: portuguese ? "Ouvi antes da pergunta. Diga de novo: “\(words)”" : "I heard that too early. Say again: “\(words)”"
        case .notTheWords: portuguese ? "Ouvi. Para confirmar, diga “\(words)”" : "I heard you. To confirm, say “\(words)”"
        case .needsTheName: portuguese ? "Há som tocando. Diga “\(name), \(words)”" : "Sound is playing. Say “\(name), \(words)”"
        case .saidOverSound: portuguese ? "Havia som tocando. Diga de novo: “\(words)”" : "Sound was playing. Say again: “\(words)”"
        case .mayBeTheComputer: portuguese ? "Silencie o som e diga “\(words)”, ou clique" : "Mute the sound and say “\(words)”, or click"
        case .mayBeTheCall: portuguese ? "Silencie a chamada e diga “\(words)”, ou clique" : "Mute the call and say “\(words)”, or click"
        case .cannotTell: portuguese ? "Segure o atalho e diga “\(words)”, ou clique" : "Hold the shortcut and say “\(words)”, or click"
        }
    }
}
