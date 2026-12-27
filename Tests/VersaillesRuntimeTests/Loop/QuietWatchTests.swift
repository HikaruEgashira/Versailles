import Foundation
import Testing
import VersaillesPlatform
@testable import VersaillesRuntime

/// Silence is judged by when the words were said, not by when they arrived.
@Suite("A question: the sound of this Mac during its answer")
struct QuietWatchTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing = true
        private var call: Bool?, asked = 0
        var looks: Int { lock.withLock { asked } }
        init(call: Bool? = false) { self.call = call }
        func start() { lock.withLock { playing = true } }
        func stop() { lock.withLock { playing = false } }
        func hangUp() { lock.withLock { call = false } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? {
            lock.withLock {
                asked += 1
                return playing
            }
        }
        func isInACall() async -> Bool? { lock.withLock { call } }
    }

    /// Words begun and ended so long ago.
    private static func said(_ began: Duration, _ ended: Duration = .zero, by time: ManualTimeSource) -> SpeechSpan {
        SpeechSpan(began: time.source.now() - began, end: time.source.now() - ended)
    }

    @Test("a word said over a video and delivered long after it stopped was not said in silence", arguments: [
        (Duration.seconds(7), AnswerGate.Sign.yes), (.milliseconds(6_300), .yes), (.milliseconds(5_500), .no),
    ])
    func deliveredLate(saidAgo: Duration, sound: AnswerGate.Sign) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, longestPause: .seconds(60), now: time.source.now)
        await watch.look()
        time.advance(by: .seconds(1))
        await watch.look()
        playback.stop()
        await watch.look()
        time.advance(by: .seconds(6))
        #expect(await watch.during(Self.said(saidAgo, .seconds(5), by: time)).sound == sound)
    }

    @Test("what began to play after the last word says nothing of an answer that comes late", arguments: [
        (Duration.milliseconds(1_380), AnswerGate.Sign.no), (.zero, .yes),
    ])
    func afterTheLastWord(later: Duration, sound: AnswerGate.Sign) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, longestPause: .seconds(60), now: time.source.now)
        playback.stop()
        await watch.look()
        time.advance(by: .seconds(2))
        await watch.look()
        let began = time.source.now()
        time.advance(by: .milliseconds(700))
        let ended = time.source.now()
        if later > .zero { await watch.look() }
        time.advance(by: later)
        playback.start()
        await watch.look()
        time.advance(by: .seconds(1))
        #expect(await watch.during(SpeechSpan(began: began, end: ended)).sound == sound)
    }

    /// Silences the playback it was given, and notes what it was asked.
    private actor Silencer: SoundSilencing {
        let playback: Playback
        private var answers: SoundSilence
        private(set) var silent: [UUID] = [], back: [UUID] = []
        init(_ playback: Playback, _ answers: SoundSilence = .silent) { (self.playback, self.answers) = (playback, answers) }
        func silence(for question: UUID) async -> SoundSilence {
            silent.append(question)
            if answers == .silent { playback.stop() }
            return answers
        }
        func giveBack(after question: UUID) async { back.append(question) }
        func now(_ answers: SoundSilence) { self.answers = answers }
    }

    @Test("what was said before the sound was gone does not count, and what is said after does")
    func silenced() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback), id = UUID()
        let watch = QuietWatch(playback, silencer: silencer, for: id, longestPause: .seconds(60), now: time.source.now)
        await watch.look()
        #expect(await watch.obstacle() == nil)
        time.advance(by: .seconds(2))
        #expect(await watch.during(Self.said(.seconds(2), by: time)).sound == .yes)
        #expect(await watch.during(Self.said(.milliseconds(1_600), by: time)).sound == .no)
        #expect(await silencer.silent == [id])
        await watch.end()
        #expect(await silencer.back == [id])
    }

    /// The volume takes a while to go down, and what plays is heard until it is.
    @Test("a sound that takes long to silence counts until it is gone", arguments: [
        (Duration.milliseconds(400), AnswerGate.Sign.yes), (.milliseconds(700), .yes), (.milliseconds(950), .no),
    ])
    func slowToSilence(saidAfter: Duration, sound: AnswerGate.Sign) async {
        struct Slow: SoundSilencing {
            let playback: Playback, time: ManualTimeSource
            func silence(for question: UUID) async -> SoundSilence {
                time.advance(by: .milliseconds(600))
                playback.stop()
                return .silent
            }
            func giveBack(after question: UUID) async {}
        }
        let time = ManualTimeSource(), playback = Playback(), asked = time.source.now()
        let watch = QuietWatch(playback, silencer: Slow(playback: playback, time: time), longestPause: .seconds(60), now: time.source.now)
        await watch.look()
        time.advance(by: .seconds(2))
        #expect(await watch.during(SpeechSpan(began: asked + saidAfter, end: time.source.now())).sound == sound)
    }

    /// The person plugs in another output, and what played goes on there: the volume that went down is not that one's.
    @Test("sound heard again after it was gone is taken away again, with nothing in between counting as silence")
    func anotherOutput() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback), id = UUID()
        let watch = QuietWatch(playback, silencer: silencer, for: id, longestPause: .seconds(60), now: time.source.now)
        await watch.look()
        time.advance(by: .seconds(2))
        await watch.look()
        let before = time.source.now()
        time.advance(by: .seconds(1))
        playback.start()
        await watch.look()
        #expect(await silencer.silent == [id, id])
        time.advance(by: .seconds(1))
        #expect(await watch.during(SpeechSpan(began: before, end: time.source.now())).sound == .yes)
        #expect(await watch.during(Self.said(.milliseconds(600), by: time)).sound == .no)
        await watch.end()
        #expect(await silencer.back == [id])
    }

    @Test("the question is read out first, and only then is the sound taken away")
    func afterTheReading() async {
        let playback = Playback(), silencer = Silencer(playback), watch = QuietWatch(playback, silencer: silencer, isReading: true)
        #expect(await watch.obstacle() == .mayBeTheComputer)
        #expect(await silencer.silent.isEmpty)
        #expect(await watch.isAboutToSilence)
        await watch.wasRead()
        #expect(await watch.obstacle() == nil)
        #expect(await silencer.silent.count == 1)
    }

    /// The sound of a call is left alone. When nobody is on it any more, the music that is left is nobody's voice either.
    @Test("sound that is left says why, and with the call over it is taken away", arguments: [true, nil] as [Bool?])
    func afterTheCall(call: Bool?) async {
        let playback = Playback(call: call), silencer = Silencer(playback), watch = QuietWatch(playback, silencer: silencer)
        for _ in 1...4 { #expect(await watch.obstacle() == (call == true ? .mayBeTheCall : .mayBeTheComputer)) }
        #expect(await silencer.silent.isEmpty, "a call is left as it is, and so is what may be one")
        playback.hangUp()
        for _ in 1...4 { #expect(await watch.obstacle() == nil) }
        #expect(await silencer.silent.count == 1)
        await watch.end()
    }

    /// The probe did not see the call, and who silences did.
    @Test func aCallOnlyTheSilencerSaw() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback, .inACall)
        let watch = QuietWatch(playback, silencer: silencer, longestPause: .seconds(60), now: time.source.now)
        #expect(await watch.obstacle() == .mayBeTheCall)
        time.advance(by: .milliseconds(100))
        #expect(await watch.during(Self.said(.milliseconds(100), by: time)).call == .yes)
    }

    @Test("an output with no volume to lower is asked for once, and nobody knowing is no silence")
    func whatIsLeft() async {
        let playback = Playback(), silencer = Silencer(playback, .impossible), watch = QuietWatch(playback, silencer: silencer)
        for _ in 1...4 { #expect(await watch.obstacle() == .mayBeTheComputer) }
        #expect(await silencer.silent.count == 1)
        let unknown = Playback(call: nil)
        unknown.stop()
        #expect(await QuietWatch(unknown).obstacle() == .onlyWithTheShortcut)
    }

    @Test("an answer may be from a call while one is heard, with no sound too, and when nobody can tell", arguments: [
        (true as Bool?, AnswerGate.Sign.yes), (nil, .unknown), (false, .no),
    ])
    func fromACall(call: Bool?, sign: AnswerGate.Sign) async {
        let time = ManualTimeSource(), playback = Playback(call: call), watch = QuietWatch(playback, longestPause: .seconds(60), now: time.source.now)
        playback.stop()
        await watch.look()
        time.advance(by: .seconds(1))
        await watch.look()
        #expect(await watch.during(Self.said(.seconds(1), by: time)).call == sign)
        playback.hangUp()
        await watch.look()
        time.advance(by: .seconds(1))
        #expect(await watch.during(Self.said(.milliseconds(1_200), by: time)).call == sign, "begun as it ended")
        #expect(await watch.during(Self.said(.milliseconds(600), by: time)).call == .no)
    }

    @Test("a question nobody closed gives the sound back all the same")
    func lost() async {
        let playback = Playback(), silencer = Silencer(playback), id = UUID()
        do {
            let watch = QuietWatch(playback, silencer: silencer, for: id)
            await watch.start()
            #expect(await watch.obstacle() == nil)
        }
        #expect(await waitUntil { await silencer.back == [id] })
    }

    @Test("nobody looks after the time it was given")
    func aLifetime() async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, every: .milliseconds(1), now: time.source.now)
        await watch.start(for: .seconds(10))
        #expect(await waitUntil { playback.looks > 3 })
        time.advance(by: .seconds(11))
        #expect(await waitUntil {
            let looks = playback.looks
            try? await Task.sleep(for: .milliseconds(60))
            return playback.looks == looks
        })
    }

    @Test("a sound never taken is not given back")
    func untouched() async {
        let playback = Playback(), silencer = Silencer(playback)
        playback.stop()
        let watch = QuietWatch(playback, silencer: silencer)
        #expect(await watch.obstacle() == nil)
        await watch.end()
        #expect(await silencer.silent.isEmpty)
        #expect(await silencer.back.isEmpty)
    }
}
