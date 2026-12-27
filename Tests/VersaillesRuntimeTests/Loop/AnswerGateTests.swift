import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Every way of answering, over everything that may play, with every time it may bring, to every kind of question. What is wrong with a
/// row is written beside what makes it, and never asked of the gate.
@Suite("The one door between a yes and what it lets run")
struct AnswerGateTests {
    typealias Sign = AnswerGate.Sign

    /// When the words were said, with the question on the screen at second 10 and everything heard by second 20.
    enum Time: String, CaseIterable {
        case byItsWords, byTheMicrophone, byTheShortcut
        case nobodyKnows, backwards, oneBackwards, stillToCome, endsLater, withNoClock
        case beforeTheQuestion, acrossTheQuestion, theVoiceCameBefore, thePartialCameBefore, justAfterTheQuestion
        case theQuestionIsNotThere, mayBeRefused

        /// Nothing in it keeps a yes from counting.
        func isGood(for origin: RequestOrigin) -> Bool {
            switch self {
            case .theQuestionIsNotThere, .mayBeRefused: false
            // It is said as it arrives.
            case _ where origin == .typed: true
            case .byItsWords, .byTheMicrophone: true
            // Nothing was said to it before it went down.
            case .byTheShortcut: origin == .shortcut
            default: false
            }
        }

        /// The words of `words`, in nanoseconds of a clock that reads 20 s now.
        func said(_ words: String, _ origin: RequestOrigin, conversation: ConversationSound?, sound: Bool?, voice: MeasuredVoice?) -> Transcript {
            func at(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }
            var said = Transcript(id: UUID(), text: words, isFinal: true, locale: "pt-BR", startedAt: Date(timeIntervalSince1970: 0),
                                  updatedAt: Date(timeIntervalSince1970: 0), providerID: "test", origin: origin, conversation: conversation, soundWhileSaid: sound)
            said.measured = voice
            switch self {
            case .byItsWords, .theQuestionIsNotThere, .mayBeRefused, .thePartialCameBefore, .withNoClock: said.wordTimes = [at(18), at(18.4), at(18.9)]
            case .byTheMicrophone: said.heardSince = at(18)
            case .byTheShortcut, .nobodyKnows: break
            case .backwards: said.wordTimes = [at(18.9), at(18.4), at(18)]
            case .oneBackwards: said.wordTimes = [at(18.4), at(18), at(18.9)]
            case .stillToCome: said.wordTimes = [at(20.1), at(20.4), at(20.9)]
            case .endsLater: said.wordTimes = [at(18), at(18.4), at(23)]
            case .beforeTheQuestion: said.wordTimes = [at(8), at(8.4), at(8.9)]
            case .acrossTheQuestion: said.wordTimes = [at(9.5), at(11.8), at(12.2)]
            case .theVoiceCameBefore: (said.wordTimes, said.voiceSince) = ([at(18), at(18.4), at(18.9)], at(9))
            // A word is known to within 0,3 s.
            case .justAfterTheQuestion: said.wordTimes = [at(10.2), at(10.6), at(11)]
            }
            return said
        }
    }

    /// What it asks, what names that, and a yes that says it.
    enum Kind: String, CaseIterable {
        case send, pay, deleteForGood, settings, forTheScreen
        var terms: [String] { switch self { case .send, .forTheScreen: ["enviar"]; case .pay: ["pagar"]; case .deleteForGood: ["apagar"]; case .settings: [] } }
        var yes: String { switch self { case .send, .forTheScreen: "pode mandar"; case .pay: "pode pagar"; case .deleteForGood: "pode apagar"; case .settings: "confirmo" } }
        /// The screen tried to give orders: what is typed may come from it.
        var takesTyping: Bool { self != .forTheScreen }
    }

    private static let origin = ContinuousClock.now
    private static func moment(_ seconds: Double) -> ContinuousClock.Instant { origin + .seconds(seconds) }
    private static let origins: [RequestOrigin] = [.typed, .shortcut, .wakePhrase, .openMicrophone]

    private static func decide(
        _ words: String, _ origin: RequestOrigin, _ time: Time, _ kind: Kind, conversation: ConversationSound? = nil, soundWhileSaid: Bool? = nil,
        voice: MeasuredVoice? = nil, sound: Sign = .no, call: Sign = .no, hasMore: Bool = false
    ) -> AnswerGate.Verdict {
        let said = time.said(words, origin, conversation: conversation, sound: soundWhileSaid, voice: voice)
        let span = SpeechSpan(said, now: moment(20), host: time == .withNoClock ? nil : 20_000_000_000, pressed: time == .byTheShortcut ? moment(17) : nil,
                              hadBegun: time == .thePartialCameBefore ? moment(9) : nil)
        var answer = AnswerGate.Answer(said, during: span)
        (answer.sound, answer.call) = (sound, call)
        return AnswerGate.decide(answer, to: AnswerGate.Question(
            terms: kind.terms, shownAt: time == .theQuestionIsNotThere ? nil : moment(10),
            mayBeRefused: hasMore || time == .mayBeRefused, takesTyping: kind.takesTyping))
    }

    /// 215,040 rows in all: none may approve with something wrong in it, and none may ask again with nothing wrong.
    @Test("the whole table: origin, sound, call, measure, times, kind of question", arguments: origins)
    func theTable(origin: RequestOrigin) {
        var rows = 0, approved = 0, wronglyApproved: [String] = [], wronglyAsked: [String] = []
        for time in Time.allCases {
            for kind in Kind.allCases {
                for voice in [nil, MeasuredVoice.room, .silence, .partly, .mixed, .loudspeaker] {
                    for (conversation, marked) in [(nil, nil), (.silence, nil), (nil, false), (.playing, nil), (nil, true), (.silence, true), (.playing, false)]
                        as [(ConversationSound?, Bool?)] {
                        for sound in Sign.allCases {
                            for call in Sign.allCases {
                                let verdict = Self.decide(kind.yes, origin, time, kind, conversation: conversation, soundWhileSaid: marked,
                                                          voice: voice, sound: sound, call: call)
                                let isSilent = sound == .no && call == .no && conversation != .playing && marked != true && (voice == nil || voice == .silence)
                                // The system does not say whether it is a call, and nothing says that something played.
                                let isHeldInTheDark = origin == .shortcut && call == .unknown && [.no, .unknown].contains(sound)
                                    && conversation != .playing && marked != true && (voice == nil || voice == .silence)
                                let isPerson = origin == .typed ? kind.takesTyping && voice != .loudspeaker : voice == .room || isSilent || isHeldInTheDark
                                let isRight = time.isGood(for: origin) && isPerson
                                rows += 1
                                if verdict == .approves { approved += 1 }
                                let row = "\(origin) \(time) \(kind) voice=\(voice?.rawValue ?? "-") \(conversation?.rawValue ?? "-") \(marked as Any) sound=\(sound) call=\(call)"
                                if verdict == .approves, !isRight { wronglyApproved.append(row) }
                                if verdict != .approves, isRight { wronglyAsked.append(row) }
                            }
                        }
                    }
                }
            }
        }
        #expect(rows == Time.allCases.count * 5 * 6 * 7 * 16)
        #expect(approved > 0)
        #expect(wronglyApproved.isEmpty, "\(wronglyApproved.count): \(wronglyApproved.prefix(5))")
        #expect(wronglyAsked.isEmpty, "\(wronglyAsked.count): \(wronglyAsked.prefix(5))")
    }

    @Test("what is left after the answer a sentence opens with", arguments: [
        ("pode apagar", ""), ("Sim.", ""), ("ok", ""), ("confirma", ""), ("sim, pode apagar", ""), ("pode apagar, por favor", ""), ("não", ""), ("sim, mas não", ""),
        ("yes, go ahead", ""), ("pode apagar, e abre o Safari", "abre o Safari"), ("Pode apagar. Que horas são?", "Que horas são?"),
        ("pode apagar e depois abre o Safari", "abre o Safari"), ("sim abre o Safari", "abre o Safari"), ("sim, pode apagar, e abre o Safari", "abre o Safari"),
        ("yes, and open Safari", "open Safari"), ("pode apagar o arquivo de ontem", nil), ("pode abrir o Safari", nil), ("confirmar presença no evento", nil),
        ("pode apagar, mas só o de ontem", nil), ("não, abre o Safari", nil), ("abre o Safari", nil), ("apaga o arquivo", nil),
    ] as [(String, String?)])
    func afterTheAnswer(text: String, rest: String?) {
        #expect(ConfirmationMatcher.afterTheAnswer(in: text, to: nil) == rest)
    }

    @Test("with something heard and still to be read, no yes counts, and the rest is as it was", arguments: origins)
    func moreOnItsWay(origin: RequestOrigin) {
        for time in Time.allCases {
            for kind in Kind.allCases {
                for words in [kind.yes, "não", "ok"] {
                    for voice in [nil, MeasuredVoice.room, .loudspeaker] {
                        let verdict = Self.decide(words, origin, time, kind, voice: voice)
                        let withMore = Self.decide(words, origin, time, kind, voice: voice, hasMore: true)
                        #expect(withMore != .approves, "\(time), \(kind)")
                        if verdict == .approves || verdict == .refuses { #expect(withMore == (verdict == .refuses ? .refuses : .asksAgain(.heardMore))) }
                    }
                }
            }
        }
    }

    @Test("in silence any whole yes is enough, by whoever says it, for anything", arguments: origins)
    func aYesInSilence(origin: RequestOrigin) {
        for kind in Kind.allCases where origin != .typed || kind.takesTyping {
            for words in ["sim", "Sim.", "pode", "confirmar", "yes", kind.yes] {
                #expect(Self.decide(words, origin, .byItsWords, kind) == .approves, "\(kind), \(words)")
            }
        }
    }

    @Test("who says yes and no refuses, and so does whoever asks to wait, over anything", arguments: [
        "não", "Cancela.", "para", "pare", "no", "cancel", "stop", "Sim, mas não", "sim... não", "pode… espera", "Pode. Não, espera aí.", "pode apagar não",
        "yes, but don't", "ok, não", "confirmo, cancela", "espera", "wait", "hold on", "deixa pra lá", "never mind", "não, obrigado", "no, don't",
        "não apaga não", "não manda", "cancela isso aí", "don't send it", "apaga não", "pode deixar pra lá", "calma",
    ])
    func aRefusal(words: String) {
        for origin in Self.origins {
            for kind in Kind.allCases {
                for time in Time.allCases {
                    #expect(Self.decide(words, origin, time, kind, conversation: .playing, voice: .mixed, sound: .yes, call: .yes) == .refuses, "\(origin), \(kind), \(time)")
                }
            }
        }
        #expect(ConfirmationMatcher.isRefusal(words) && ConfirmationMatcher.isAnswerAlone(words))
        #expect(!ConfirmationMatcher.beginsAsAYes(words))
    }

    @Test("what only has a yes in it is no whole yes", arguments: [
        "ok", "sim eu fui lá ontem", "pode ser que ele venha", "abre o Notas", "pode abrir o Notas", "a gente precisa confirmar", "confirmar presença no evento",
        "sim manda pra Ana também", "manda", "apagar", "hmm", "",
    ])
    func notAWholeYes(words: String) {
        for origin in Self.origins {
            for kind in Kind.allCases { #expect(Self.decide(words, origin, .byItsWords, kind) == .asksAgain(.notTheWords), "\(origin), \(kind)") }
        }
    }

    @Test("the act of one question is no yes to another")
    func anotherAct() {
        #expect(Self.decide("pode mandar", .shortcut, .byItsWords, .deleteForGood) == .asksAgain(.notTheWords))
        #expect(Self.decide("pode apagar", .shortcut, .byItsWords, .send) == .asksAgain(.notTheWords))
    }

    @Test("a question is somebody else's in an open microphone, and only there")
    func aQuestion() {
        #expect(Self.decide("Confirma?", .openMicrophone, .byItsWords, .send, voice: .room) == .asksAgain(.notTheWords))
        for origin in [RequestOrigin.typed, .shortcut, .wakePhrase] { #expect(Self.decide("Confirma?", origin, .byItsWords, .send) == .approves) }
    }

    @Test("it says why it asks again")
    func why() {
        func reason(_ time: Time = .byItsWords, voice: MeasuredVoice? = nil, sound: Sign = .no, call: Sign = .no) -> AnswerGate.Verdict {
            Self.decide("sim", .wakePhrase, time, .send, voice: voice, sound: sound, call: call)
        }
        #expect(reason(.nobodyKnows) == .asksAgain(.unknownStart) && reason(.backwards) == .asksAgain(.unknownStart))
        #expect(reason(.beforeTheQuestion) == .asksAgain(.saidBeforeTheQuestion) && reason(.theQuestionIsNotThere) == .asksAgain(.saidBeforeTheQuestion))
        #expect(reason(.mayBeRefused) == .asksAgain(.heardMore))
        #expect(reason(sound: .yes) == .asksAgain(.saidOverSound) && reason(voice: .mixed) == .asksAgain(.saidOverSound))
        #expect(reason(call: .yes) == .asksAgain(.mayBeTheCall) && reason(sound: .yes, call: .yes) == .asksAgain(.mayBeTheCall))
        #expect(reason(sound: .unknown) == .asksAgain(.cannotTell) && reason(sound: .unseen, call: .unseen) == .asksAgain(.cannotTell))
        #expect(reason(call: .unknown) == .asksAgain(.onlyWithTheShortcut) && reason(sound: .unknown, call: .unknown) == .asksAgain(.onlyWithTheShortcut))
        #expect(reason(sound: .yes, call: .unknown) == .asksAgain(.saidOverSound) && reason(voice: .partly, call: .unknown) == .asksAgain(.saidOverSound))
        #expect(reason(voice: .loudspeaker) == .asksAgain(.loudspeaker))
        #expect(Self.decide("sim", .typed, .byItsWords, .forTheScreen) == .asksAgain(.onlyByHand))
    }

    /// macOS 14.0 and 14.1 say nothing of sound nor of calls, and any system may fail to.
    @Test("where nobody can tell whether it is a call, the shortcut held is enough, unless something is known to play", arguments: [
        (Sign.unknown, Sign.unknown, nil as MeasuredVoice?, AnswerGate.Verdict.approves), (.no, .unknown, nil, .approves), (.unknown, .unknown, .silence, .approves),
        (.unknown, .unknown, .loudspeaker, .asksAgain(.loudspeaker)), (.unknown, .unknown, .mixed, .asksAgain(.saidOverSound)),
        (.yes, .unknown, nil, .asksAgain(.saidOverSound)), (.yes, .unknown, .room, .approves), (.unknown, .yes, nil, .asksAgain(.mayBeTheCall)),
        // Nobody looked: that is no system that cannot say.
        (.unseen, .unseen, nil, .asksAgain(.cannotTell)), (.unseen, .unknown, nil, .asksAgain(.cannotTell)), (.unknown, .no, nil, .asksAgain(.cannotTell)),
    ])
    func theShortcutInTheDark(sound: Sign, call: Sign, voice: MeasuredVoice?, verdict: AnswerGate.Verdict) {
        for kind in Kind.allCases {
            #expect(Self.decide("sim", .shortcut, .byItsWords, kind, voice: voice, sound: sound, call: call) == verdict, "\(kind)")
        }
    }

    @Test("each reason says something of its own, in both languages")
    func theLines() {
        for languages in [["pt-BR"], ["en-US"]] {
            let lines = AnswerSetAside.allCases.map { $0.line(saying: "sim", preferredLanguages: languages) }
            #expect(Set(lines).count == lines.count && lines.allSatisfy { !$0.isEmpty && !$0.contains("\n") })
        }
    }

    // MARK: When

    @Test("the pause before a word may be in its time: only the voice heard inside it says so", arguments: [
        ([10, 14, 14.5], 13.5, 13.5), ([10, 14, 14.5], nil, 10), ([10, 14, 14.5], 13.9, 10), ([10, 14, 14.5], 9, 9), ([10, 10.4, 10.9], 10.1, 10.1),
        ([10, 9, 11], 10.5, nil), ([10], 12, 10),
    ] as [([Double], Double?, Double?)])
    func theBeginning(times: [Double], voice: Double?, start: Double?) {
        func at(_ seconds: Double) -> UInt64 { UInt64(seconds * 1_000_000_000) }
        #expect(Transcript.earliestStart(of: times.map(at), voice: voice.map(at)) == start.map(at))
    }

    // MARK: The sound around it

    private struct Look { var at: Double, sign: Sign }
    /// Looks every 0,15 s from second 0 to second 20. `heard`: when there was something, `blind`: when nobody could tell.
    private static func history(_ heard: ClosedRange<Double>? = nil, blind: ClosedRange<Double>? = nil, skipping: ClosedRange<Double>? = nil) -> SignHistory {
        var history = SignHistory(longestPause: QuietWatch.longestPause)
        for look in 0...133 {
            let time = Double(look) * 0.15
            if skipping?.contains(time) == true { continue }
            history.note(heard?.contains(time) == true ? .yes : blind?.contains(time) == true ? .unknown : .no, asked: moment(time), answered: moment(time + 0.001))
        }
        return history
    }

    /// The speech goes from second 10 to second 11, and is heard whole at second 20.
    @Test("what plays counts from a little before the first word to the last one", arguments: [
        (nil, .no), (8...8.5, .no), (9...9.65, .no), (9...9.75, .yes), (9.5...10.5, .yes), (10.4...10.6, .yes), (10.8...15, .yes), (11.2...15, .no),
        (12.38...20, .no), (0...20, .yes),
    ] as [(ClosedRange<Double>?, Sign)])
    func whatPlays(heard: ClosedRange<Double>?, sign: Sign) {
        let span = SpeechSpan(began: Self.moment(10), end: Self.moment(11))
        #expect(Self.history(heard).during(span) == sign)
        #expect(Self.history(blind: heard).during(span) == (sign == .yes ? .unknown : sign))
    }

    @Test("with nobody looking, nobody knows", arguments: [(9.8...10.6, .unseen), (10.2...10.4, .no), (0...10.2, .unseen), (12...14, .no), (10.4...20, .unseen)]
        as [(ClosedRange<Double>, Sign)])
    func nobodyLooked(skipping: ClosedRange<Double>, sign: Sign) {
        #expect(Self.history(skipping: skipping).during(SpeechSpan(began: Self.moment(10), end: Self.moment(11))) == sign)
        #expect(SignHistory(longestPause: .seconds(1)).during(SpeechSpan(began: Self.moment(10), end: Self.moment(11))) == .unseen)
        #expect(Self.history().during(SpeechSpan(began: nil, end: Self.moment(11))) == .unseen)
        #expect(Self.history(blind: 0...20, skipping: skipping).during(SpeechSpan(began: Self.moment(10), end: Self.moment(11))) == (sign == .no ? .unknown : sign))
    }
}
