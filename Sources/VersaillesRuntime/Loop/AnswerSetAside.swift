import Foundation
import VersaillesCore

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

/// Why a yes to the question on the screen did not count. The pill says it each time, with what to say instead.
enum AnswerSetAside: String, Hashable, Sendable, CaseIterable {
    /// It came out of this computer.
    case loudspeaker
    /// It was said before there was a question.
    case saidBeforeTheQuestion
    /// Nobody knows when it began, or what was told of it cannot be.
    case unknownStart
    /// Something else was heard, and nobody knew in time what it was: it may have been a refusal.
    case heardMore
    /// "Ok", or "confirma?" to somebody else.
    case notTheWords
    /// Sound was playing, and now is not.
    case saidOverSound
    /// Sound is playing, and the output has no volume the app can lower.
    case mayBeTheComputer
    /// Somebody is on a call, whose sound is left alone.
    case mayBeTheCall
    /// Nobody knows whether sound plays, or who listened does not agree.
    case cannotTell
    /// The system does not say whether somebody is on a call: only who holds the shortcut is known to be here.
    case onlyWithTheShortcut
    /// It was typed, and what is asked may have been written by the screen.
    case onlyByHand

    /// Whether somebody may be there, trying to answer: a video does not keep the question open.
    var isSomebodyTrying: Bool { self != .loudspeaker }
    /// Whether words measured to come from the room would have been enough.
    var isAboutSound: Bool { [.saidOverSound, .mayBeTheComputer, .mayBeTheCall, .cannotTell, .onlyWithTheShortcut].contains(self) }

    /// One line. `words`: what answers the question. `shortcut`: the one to hold; nil when there is none.
    func line(saying words: String, shortcut: String? = nil, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let portuguese = SpokenMessages.isPortuguese(preferredLanguages)
        return switch self {
        case .loudspeaker: portuguese ? "Isso saiu do computador. Diga você: “\(words)”" : "That came from the computer. Say “\(words)” yourself"
        case .saidBeforeTheQuestion: portuguese ? "Ouvi antes da pergunta. Diga de novo: “\(words)”" : "I heard that too early. Say again: “\(words)”"
        case .unknownStart: portuguese ? "Não ouvi o começo. Diga de novo: “\(words)”" : "I missed the beginning. Say again: “\(words)”"
        case .heardMore: portuguese ? "Ouvi outra fala junto. Diga de novo: “\(words)”" : "I heard more than that. Say again: “\(words)”"
        case .notTheWords: portuguese ? "Ouvi. Para confirmar, diga “\(words)”" : "I heard you. To confirm, say “\(words)”"
        case .saidOverSound: portuguese ? "Havia som tocando. Diga de novo: “\(words)”" : "Sound was playing. Say again: “\(words)”"
        case .mayBeTheComputer: portuguese ? "Silencie o som e diga “\(words)”, ou clique" : "Mute the sound and say “\(words)”, or click"
        case .mayBeTheCall: portuguese ? "Silencie a chamada e diga “\(words)”, ou clique" : "Mute the call and say “\(words)”, or click"
        case .cannotTell: portuguese ? "Não sei se há som tocando. Diga “\(words)” ou clique" : "I can't tell if sound is playing. Say “\(words)” or click"
        case .onlyWithTheShortcut: SpokenMessages.howToConfirm(shortcut: shortcut, saying: words, preferredLanguages: preferredLanguages)
        case .onlyByHand: portuguese ? "Para isto, clique no botão" : "For this one, click the button"
        }
    }
}
