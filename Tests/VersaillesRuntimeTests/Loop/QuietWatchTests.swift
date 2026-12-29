import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Silence is judged by when the words were said, not by when they arrived.
@Suite("A question: the sound of this Mac during its answer")
struct QuietWatchTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing = true
        private var call: Bool?, asked = 0, slowness: (@Sendable () async -> Void)?
        /// Each reading of the sound takes this.
        func takes(_ time: @escaping @Sendable () async -> Void) { lock.withLock { slowness = time } }
        var looks: Int { lock.withLock { asked } }
        /// False of a system that never tells, as macOS before 14.2.
        let saysWhatPlays: Bool
        init(call: Bool? = false, saysWhatPlays: Bool = true) { (self.call, self.saysWhatPlays) = (call, saysWhatPlays) }
        func start() { lock.withLock { playing = true } }
        func stop() { lock.withLock { playing = false } }
        func hangUp() { lock.withLock { call = false } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? {
            await lock.withLock { slowness }?()
            return lock.withLock {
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
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
        await watch.look()
        time.advance(by: .seconds(1))
        await watch.look()
        playback.stop()
        await watch.look()
        time.advance(by: .seconds(6))
        #expect(await watch.during(Self.said(saidAgo, .seconds(5), by: time)).sound == sound)
    }

    @Test("a reading that comes late is one nobody made of what was said meanwhile", arguments: [
        (Duration.milliseconds(74), AnswerGate.Sign.no), (.milliseconds(75), .unseen), (.milliseconds(100), .unseen), (.milliseconds(600), .unseen),
    ])
    func comesLate(reading: Duration, sound: AnswerGate.Sign) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, longestLook: .seconds(60), clock: time.source)
        playback.stop()
        playback.takes { time.advance(by: reading) }
        await watch.look()
        await watch.look()
        #expect(await watch.during(Self.said(reading, by: time)).sound == sound)
    }

    @Test("what began to play after the last word says nothing of an answer that comes late", arguments: [
        (Duration.milliseconds(1_380), AnswerGate.Sign.no), (.zero, .yes),
    ])
    func afterTheLastWord(later: Duration, sound: AnswerGate.Sign) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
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

    /// A quiet reading can be of any instant between the request and the reply.
    @Test(arguments: [(74, AnswerGate.Sign.no), (75, .unseen), (150, .unseen), (300, .unseen)])
    func possibleGap(milliseconds: Int, expected: AnswerGate.Sign) {
        let start = ContinuousClock.now
        var history = SignHistory(longestPause: QuietWatch.longestPause)
        history.note(.no, asked: start, answered: start)
        for at in [75, 150, 225] {
            let asked = start + .milliseconds(at)
            history.note(.no, asked: asked, answered: asked + .milliseconds(milliseconds))
        }
        let span = SpeechSpan(began: start + .milliseconds(5), end: start + .milliseconds(190))
        #expect(history.during(span) == expected)
    }

    /// Even a system that stops answering must leave the question open and be heard again when it returns.
    @Test func unansweredReadings() async {
        let blocked = LoopLatch(), count = Box(0), result = Box<AnswerGate.Sign?>(nil)
        let playback = Playback(), watch = QuietWatch(playback)
        playback.stop()
        await watch.look()
        playback.takes {
            count.update { $0 += 1 }
            await blocked.enterAndWait()
        }
        let began = ContinuousClock.now
        await watch.start()
        #expect(await waitUntil { count.value == 5 })
        let span = SpeechSpan(began: began, end: .now)
        let verdict = Task { result.value = await watch.during(span).sound }
        let returned = await waitUntil(timeout: .seconds(2)) { result.value != nil }
        #expect(count.value == 5)
        await blocked.open()
        await verdict.value
        #expect(returned)
        #expect(result.value == .unseen)
        playback.takes {}
        await watch.look()
        #expect(await watch.obstacle() == nil)
        await watch.end()
    }

    /// Whatever clock the question is on: one that passes waits at once must not give up before the reading comes.
    @Test func aStuckReadingIsGivenUpAfterTwoRealSeconds() async {
        let time = ManualTimeSource(), playback = Playback(), blocked = LoopLatch()
        let watch = QuietWatch(playback, clock: time.source)
        playback.stop()
        await watch.look()
        playback.takes { await blocked.enterAndWait() }
        let asked = ContinuousClock.now
        #expect(await watch.during(Self.said(.zero, by: time)).sound == .unseen)
        let waited = ContinuousClock.now - asked
        await blocked.open()
        #expect(waited >= .seconds(2) && waited < .seconds(30), "\(waited)")
        #expect(time.elapsed == .zero)
    }

    /// A slow call lookup must not keep a word from being heard on the other output.
    @Test func soundWhileCheckingTheCall() async {
        let call = LoopLatch(), reads = Box(0)
        struct SlowCall: MediaPlaybackProbing {
            let call: LoopLatch, reads: Box<Int>
            func isAudioPlaying() async -> Bool? { false }
            func isInACall() async -> Bool? { await call.enterAndWait(); return false }
            func isAnySoundPlaying() async -> Bool? { reads.update { $0 += 1 }; return false }
        }
        let watch = QuietWatch(SlowCall(call: call, reads: reads))
        await watch.start()
        #expect(await call.waitUntilEntered())
        let before = reads.value
        let keptListening = await waitUntil(timeout: .seconds(2)) { reads.value >= before + 2 }
        await call.open()
        await watch.end()
        #expect(keptListening)
    }

    /// A slow positive reading must survive a newer, faster silence.
    @Test func lateSound() async {
        actor Output: MediaPlaybackProbing {
            let first = LoopLatch()
            var checkedAgain = false
            func isAudioPlaying() async -> Bool? { false }
            func isInACall() async -> Bool? { false }
            func isAnySoundPlaying() async -> Bool? {
                if await first.hasEntered { checkedAgain = true; return false }
                await first.enterAndWait()
                return true
            }
        }
        let output = Output(), watch = QuietWatch(output)
        await watch.start()
        #expect(await output.first.waitUntilEntered())
        let began = ContinuousClock.now
        let overlapped = await waitUntil(timeout: .seconds(2)) { await output.checkedAgain }
        let end = ContinuousClock.now
        await output.first.open()
        #expect(overlapped)
        #expect(await watch.during(SpeechSpan(began: began, end: end)).sound == .yes)
        await watch.end()
    }

    enum Reading: CaseIterable { case missed, heard, late, quiet }

    /// A short answer, delivered when the output is playing again. A quiet reading belongs to the instant it began.
    @Test(arguments: Reading.allCases, [false, true])
    func oneWord(reading: Reading, realTime: Bool) async throws {
        let time = ManualTimeSource(), playback = Playback()
        let clock: TextModelWaitClock = realTime ? .continuous : time.source
        let start = clock.now()
        let instant = Box(start)
        let watch = QuietWatch(playback, longestLook: .seconds(60), clock: TextModelWaitClock(now: { instant.value }, sleep: clock.sleep))
        playback.stop()
        @Sendable func advance(_ milliseconds: Int) async throws {
            if realTime { try await Task.sleep(for: .milliseconds(milliseconds)) }
            else { time.advance(by: .milliseconds(milliseconds)) }
            instant.value = clock.now()
        }
        if reading == .late { playback.takes { try? await advance(470) } }
        await watch.look()
        let began = start + .milliseconds(5)
        let end = began + .milliseconds(450)
        var covered = true
        switch reading {
        case .missed:
            try await advance(472)
            await watch.look()
        case .heard:
            try await advance(250)
            playback.start()
            await watch.look()
            try await advance(222)
        case .late:
            playback.takes {}
        case .quiet:
            for _ in 0..<8 {
                let previous = instant.value
                try await advance(60)
                // A busy runner may sleep through a reading. That is a gap too, even in a quiet room.
                if previous < end, instant.value - previous >= QuietWatch.longestPause { covered = false }
                await watch.look()
            }
        }
        if reading != .quiet {
            try await advance(150)
            playback.start()
        }
        let span = SpeechSpan(began: began, end: end)
        let result = await watch.during(span)
        let expected: AnswerGate.Sign = switch reading {
        case .quiet: covered ? .no : .unseen
        case .missed: .unseen
        case .heard, .late: .yes
        }
        #expect(result.sound == expected)
        let question = AnswerGate.Question(shownAt: start - .seconds(1))
        for word in ["sim", "yes"] {
            var answer = AnswerGate.Answer(words: word, origin: .openMicrophone, span: span, sound: result.sound, call: result.call)
            #expect((AnswerGate.decide(answer, to: question) == .approves) == (reading == .quiet && covered))
            answer.voice = .room
            #expect(AnswerGate.decide(answer, to: question) == .approves)
            answer.voice = .loudspeaker
            #expect(AnswerGate.decide(answer, to: question) == .asksAgain(.loudspeaker))
        }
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
        let watch = QuietWatch(playback, silencer: silencer, for: id, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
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
        let watch = QuietWatch(playback, silencer: Slow(playback: playback, time: time), longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
        await watch.look()
        time.advance(by: .seconds(2))
        #expect(await watch.during(SpeechSpan(began: asked + saidAfter, end: time.source.now())).sound == sound)
    }

    /// The person plugs in another output, and what played goes on there: the volume that went down is not that one's.
    @Test("sound heard again after it was gone is taken away again, with nothing in between counting as silence")
    func anotherOutput() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback), id = UUID()
        let watch = QuietWatch(playback, silencer: silencer, for: id, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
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
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback), watch = QuietWatch(playback, silencer: silencer, isReading: true, longestLook: .seconds(60), clock: time.source)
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
        let time = ManualTimeSource(), playback = Playback(call: call), silencer = Silencer(playback), watch = QuietWatch(playback, silencer: silencer, longestLook: .seconds(60), clock: time.source)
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
        let watch = QuietWatch(playback, silencer: silencer, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
        #expect(await watch.obstacle() == .mayBeTheCall)
        time.advance(by: .milliseconds(100))
        #expect(await watch.during(Self.said(.milliseconds(100), by: time)).call == .yes)
    }

    @Test("an output with no volume to lower is asked for once, and nobody knowing is no silence")
    func whatIsLeft() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback, .impossible), watch = QuietWatch(playback, silencer: silencer, longestLook: .seconds(60), clock: time.source)
        for _ in 1...4 { #expect(await watch.obstacle() == .mayBeTheComputer) }
        #expect(await silencer.silent.count == 1)
        let unknown = Playback(call: nil, saysWhatPlays: false), unread = Playback(call: nil)
        unknown.stop()
        unread.stop()
        #expect(await QuietWatch(unknown, longestLook: .seconds(60), clock: time.source).obstacle() == .onlyWithTheShortcut)
        #expect(await QuietWatch(unread, longestLook: .seconds(60), clock: time.source).obstacle() == .cannotTell)
    }

    @Test("an answer may be from a call while one is heard, with no sound too, and when nobody can tell", arguments: [
        (true as Bool?, AnswerGate.Sign.yes, true), (nil, .unknown, false), (nil, .unseen, true), (false, .no, true),
    ])
    func fromACall(call: Bool?, sign: AnswerGate.Sign, saysWhatPlays: Bool) async {
        let time = ManualTimeSource(), playback = Playback(call: call, saysWhatPlays: saysWhatPlays), watch = QuietWatch(playback, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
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

    /// A browser that does not say what its page is. With nobody at the microphone it is a video: its sound is taken away, and the answer
    /// is heard in silence. What came out of the loudspeaker approves nothing, in a video or in a call.
    @Test("a video in a browser waits for the answer, and what may be a call is left as it is", arguments: [(true, false), (false, false), (true, true)])
    func aBrowser(isMicrophoneFree: Bool, showsAMeeting: Bool) async {
        final class Page: MediaPlaybackProbing, SoundSilencing, @unchecked Sendable {
            private let lock = NSLock(), isMicrophoneFree: Bool, showsAMeeting: Bool
            private var playing = true
            init(isMicrophoneFree: Bool, showsAMeeting: Bool) { (self.isMicrophoneFree, self.showsAMeeting) = (isMicrophoneFree, showsAMeeting) }
            func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
            func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
            func isInACall() async -> Bool? {
                let playing = lock.withLock { playing }
                return Self.isInACall([nil], isMicrophoneFree: { isMicrophoneFree }, isAudible: { playing }, showsAMeeting: { showsAMeeting })
            }
            func silence(for question: UUID) async -> SoundSilence {
                lock.withLock { playing = false }
                return .silent
            }
            func giveBack(after question: UUID) async { lock.withLock { playing = true } }
        }
        let time = ManualTimeSource(), page = Page(isMicrophoneFree: isMicrophoneFree, showsAMeeting: showsAMeeting)
        let isAVideo = isMicrophoneFree && !showsAMeeting
        let watch = QuietWatch(page, silencer: page, longestPause: .seconds(60), longestLook: .seconds(60), clock: time.source)
        let question = AnswerGate.Question(shownAt: time.source.now())
        time.advance(by: .seconds(1))
        await watch.look()
        func says(_ began: Duration, _ voice: MeasuredVoice?) async -> AnswerGate.Verdict {
            let span = Self.said(began, by: time), heard = await watch.during(span)
            return AnswerGate.decide(.init(words: "sim", origin: .openMicrophone, span: span, sound: heard.sound, call: heard.call, voice: voice), to: question)
        }
        #expect(await says(.milliseconds(300), nil) != .approves, "nobody knows who said it")
        for voice in [MeasuredVoice.partly, .mixed] { #expect(await says(.milliseconds(300), voice) == .asksAgain(.saidOverSound)) }
        #expect(await says(.milliseconds(300), .loudspeaker) == .asksAgain(.loudspeaker))
        #expect(await says(.milliseconds(300), .room) == .approves, "somebody who speaks over it")
        time.advance(by: .seconds(3))
        await watch.look()
        time.advance(by: .seconds(1))
        #expect(await says(.milliseconds(700), nil) == (isAVideo ? .approves : .asksAgain(.saidOverSound)))
        #expect(await says(.milliseconds(700), .loudspeaker) == .asksAgain(.loudspeaker))
        #expect(await page.isAnySoundPlaying() == !isAVideo, "the sound of a meeting is left as it is")
        await watch.end()
        #expect(await page.isAnySoundPlaying() == true)
    }

    @Test("a question nobody closed gives the sound back all the same")
    func lost() async {
        let playback = Playback(), silencer = Silencer(playback), id = UUID()
        do {
            let watch = QuietWatch(playback, silencer: silencer, for: id, longestLook: .seconds(60), clock: ManualTimeSource().source)
            await watch.start()
            #expect(await watch.obstacle() == nil)
        }
        #expect(await waitUntil { await silencer.back == [id] })
    }

    @Test("nobody looks after the time it was given")
    func aLifetime() async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, every: .milliseconds(1), longestLook: .seconds(60), clock: time.source)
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
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback)
        playback.stop()
        let watch = QuietWatch(playback, silencer: silencer, longestLook: .seconds(60), clock: time.source)
        #expect(await watch.obstacle() == nil)
        await watch.end()
        #expect(await silencer.silent.isEmpty)
        #expect(await silencer.back.isEmpty)
    }
}
