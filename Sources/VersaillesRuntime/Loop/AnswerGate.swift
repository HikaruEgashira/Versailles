import Foundation
import VersaillesCore

/// The one door between a yes and the step it lets run. Every way of answering goes through `decide`: the name, the shortcut held, an open
/// conversation, the question of the model, and words that came while the question was still being put on the screen.
///
/// Nothing here waits, listens or looks: it is told what was asked and what was heard, and says what that is worth. What nobody knows, a
/// time that cannot be and two listeners that disagree never approve: the question stays, and says what to do.
///
/// A yes is worth the same whoever says it and whatever it approves, a payment or a deletion for good included. What is asked of it:
/// - all of it approves (`ConfirmationMatcher`): "sim, mas não" refuses;
/// - it was heard as it was said: a cough read louder may be any word (`Transcript.wasRaised`). A no counts all the same;
/// - it began with its question on the screen, and since then no refusal stands and nothing heard is still to be read (`WordsOnTheirWay`);
/// - nothing of this computer and nobody on a call was to be heard meanwhile, or the voice was measured to be in the room. The name and
///   the shortcut are no such proof: a video says the name, and the microphone of the shortcut hears the video too.
///
/// There is one exception, for a system that does not say whether somebody is on a call, as macOS before 14.2, which says nothing of sound
/// either: no yes would ever count there. With no sound known of, the shortcut held is enough: whoever holds it is at the computer.
enum AnswerGate {
    enum Verdict: Hashable, Sendable {
        case approves
        case refuses
        /// Nothing is done, and the question stays.
        case asksAgain(AnswerSetAside)
    }

    /// What somebody who listened says of a stretch of speech.
    enum Sign: Hashable, Sendable, CaseIterable {
        /// `unknown`: the system does not say, however often it is asked. `unseen`: nobody looked at the right moment, and said again it is known.
        case no, yes, unknown, unseen

        init(_ heard: Bool?) { self = heard.map { $0 ? .yes : .no } ?? .unknown }
    }

    struct Question: Sendable {
        /// The words that name what it asks for (`terms(for:evaluation:given:)`).
        var terms: [String] = []
        /// What it asks to do to an item, which said back answers it.
        var act: ItemAct?
        /// Since when it can be read; nil while it is still on its way to the screen.
        var shownAt: ContinuousClock.Instant?
        /// A refusal stands since it came, or something heard since then is still to be read.
        var mayBeRefused = false
        /// The screen tried to give orders, or nobody knows what the step acts on: what is typed may come from there as well.
        var takesTyping = true
    }

    struct Answer: Sendable {
        /// All that was said, without the name.
        var words: String
        var origin: RequestOrigin
        var span: SpeechSpan
        /// What whoever heard the words says of the sound of this computer meanwhile; nobody, when empty.
        var signs: [Sign] = []
        /// What the question heard of it by itself (`QuietWatch`), and of a call.
        var sound = Sign.unknown
        var call = Sign.unknown
        /// What the words were measured to be, against what this computer played.
        var voice: MeasuredVoice?
        /// It came in too low, and was only understood once read louder.
        var wasRaised = false
    }

    static func decide(_ answer: Answer, to question: Question) -> Verdict {
        let reading = ConfirmationMatcher.classify(answer.words, to: question.act, expectedTerms: question.terms)
        if reading == .reject { return .refuses }
        if answer.wasRaised { return .asksAgain(.tooLow) }
        guard reading == .approve else { return .asksAgain(.notTheWords) }
        // "Confirma?" may be said to somebody else in the room.
        if answer.origin == .openMicrophone, !ConfirmationMatcher.isAnswerAlone(answer.words, to: question.act) { return .asksAgain(.notTheWords) }
        if answer.voice == .loudspeaker { return .asksAgain(.loudspeaker) }

        guard let shownAt = question.shownAt else { return .asksAgain(.saidBeforeTheQuestion) }
        if let hadBegun = answer.span.hadBegun, hadBegun < shownAt { return .asksAgain(.saidBeforeTheQuestion) }
        guard let start = answer.span.earliest else { return .asksAgain(.unknownStart) }
        if start < shownAt { return .asksAgain(.saidBeforeTheQuestion) }
        if question.mayBeRefused { return .asksAgain(.heardMore) }

        if answer.origin == .typed { return question.takesTyping ? .approves : .asksAgain(.onlyByHand) }
        if answer.voice == .room { return .approves }
        let sounds = answer.signs + [answer.sound] + (answer.voice.map { [$0 == .silence ? .no : .yes] } ?? [])
        if answer.call == .no, sounds.allSatisfy({ $0 == .no }) { return .approves }
        if answer.call == .yes { return .asksAgain(.mayBeTheCall) }
        if sounds.contains(.yes) { return .asksAgain(.saidOverSound) }
        guard answer.call == .unknown, !sounds.contains(.unseen) else { return .asksAgain(.cannotTell) }
        return answer.origin == .shortcut ? .approves : .asksAgain(.onlyWithTheShortcut)
    }
}

/// When something was said, from its first word to its last.
struct SpeechSpan: Hashable, Sendable {
    typealias Instant = ContinuousClock.Instant
    /// How far the time told for a word may be from when it was said, and how long the sound of a loudspeaker is still in the room.
    static let slack = StopOnlyListener.wordStartError

    /// When it began, as it was told; nil when nobody knows, or when the times that came cannot be.
    private(set) var began: Instant?
    /// When it ended, or when it was all heard.
    private(set) var end: Instant
    /// It had begun by then, whatever the words tell.
    var hadBegun: Instant?
    /// On the footing of `began`: the first voice a text that tells no times may be of, when it came before the last one.
    private(set) var mayHaveBegun: Instant?
    /// Nothing was heard before `began`: it is when the shortcut went down, or when it was typed.
    private var isExact = false

    /// `isExact`: nothing could be heard before `began`.
    init(began: Instant?, end: Instant, hadBegun: Instant? = nil, isExact: Bool = false) {
        (self.began, self.end, self.hadBegun, self.isExact) = (began.flatMap { $0 <= end ? $0 : nil }, end, hadBegun, isExact)
    }

    /// The words of `transcript`, on the clock that read `host` at `now`. Without a time of theirs, those of the shortcut began when it
    /// went down (`pressed`), at the earliest. Times that go backwards, or that are still to come, tell nothing, and nothing else is tried
    /// in their place.
    init(_ transcript: Transcript, now: Instant, host: UInt64?, pressed: Instant? = nil, hadBegun: Instant? = nil) {
        if transcript.origin == .typed {
            self.init(began: now, end: now, isExact: true)
            return
        }
        func moment(_ time: UInt64, atMost late: Duration = .zero) -> Instant? {
            guard let host else { return nil }
            if time > host { return .nanoseconds(Int64(clamping: time - host)) <= late ? now : nil }
            return now - .nanoseconds(Int64(clamping: host - time))
        }
        let times = transcript.wordTimes ?? [], hasTimes = !times.isEmpty || transcript.voiceSince != nil || transcript.heardSince != nil
        guard hasTimes, host != nil else {
            self.init(began: transcript.origin == .shortcut ? pressed : nil, end: now, hadBegun: hadBegun, isExact: true)
            return
        }
        // When the last word ended, which comes after when it began.
        let ended = times.count > 1 ? times.last.flatMap { moment($0, atMost: Self.slack) } : now
        self.init(began: ended == nil ? nil : transcript.earliestStart.flatMap { moment($0) }, end: ended ?? now, hadBegun: hadBegun)
    }

    /// An answer that the microphone opened only for it heard: it allows for the slack by itself.
    init(_ answer: SpokenAnswer, now: Instant) {
        let end = min(answer.ended ?? now, now)
        // A short word, or one just heard, may be over sooner than that.
        self.init(began: answer.isGuessed || answer.began > end ? nil : min(answer.began + Self.slack, end), end: end,
                  hadBegun: min(answer.mayHaveBegun ?? answer.began, answer.began))
        mayHaveBegun = answer.mayHaveBegun.map { min($0 + Self.slack, end) }
    }

    /// The first moment in which it may have begun.
    var earliest: Instant? { began.map { isExact ? $0 : $0 - Self.slack } }
    /// As `began`, of the first voice it may be of: what was heard around it counts from then on.
    var firstBegan: Instant? { began.map { min($0, mayHaveBegun ?? $0) } }
    /// A sound that was over by then had nothing to do with it.
    var soundFrom: Instant? { firstBegan.map { $0 - Self.slack } }
}

extension AnswerGate.Answer {
    /// `transcript`, without the name it was said after.
    init(_ transcript: Transcript, during span: SpeechSpan) {
        self.init(words: transcript.text, origin: transcript.origin, span: span)
        signs = [transcript.conversation.map { $0 == .silence ? .no : .yes }, transcript.soundWhileSaid.map { .init($0) }].compactMap(\.self)
        (voice, wasRaised) = (transcript.measured, transcript.wasRaised)
    }
}

extension AnswerGate {
    /// The screen tried to give orders, or nobody knows what the step acts on.
    static func takesTyping(_ evaluation: SafetyEvaluation?) -> Bool {
        evaluation.map { !$0.requiresPhysicalConfirmation && $0.voiceConfirmationAllowed } ?? true
    }

    /// The acts a question is about, in the words an answer may name them with: "pode apagar" is worth "sim" there, and nothing to a
    /// question about something else. The gate's own come first; a loss that can be undone has none there, and is a deletion or a closing
    /// by what the question says.
    static func terms(for request: ConfirmationRequest, evaluation: SafetyEvaluation?, given: [String]) -> [String] {
        guard let evaluation else { return given }
        if !Set(evaluation.reasons).isDisjoint(with: [.permanentDelete, .catastrophicDestruction]) { return ["apagar"] }
        guard given.isEmpty, evaluation.reasons.contains(.possibleDataLoss) else { return given }
        if case let .press(combo) = request.step.action {
            if combo.key == "delete" || combo.key == "forward-delete" { return ["apagar"] }
            if combo.isCloseOrQuitCommand { return ["fechar"] }
            // Ctrl+D on Windows, by the end of the question, which is after the name of the item.
            if ["para a Lixeira?", "to the Recycle Bin?"].contains(where: request.summary.hasSuffix) { return ["apagar"] }
        }
        let letters = String(request.summary.map { $0.isLetter ? $0 : " " })
        let acts = ConfirmationResponseEvaluator.sayingTheTerms(letters, ["apagar", "fechar"]).split(separator: " ")
        return ["apagar", "fechar"].first { acts.contains(Substring($0)) }.map { [$0] } ?? []
    }

    /// What the pill says to answer with: it is enough for any question.
    static func words(portuguese: Bool) -> String { portuguese ? "sim" : "yes" }
}
