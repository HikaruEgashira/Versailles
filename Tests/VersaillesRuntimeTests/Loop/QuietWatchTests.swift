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
        private var call: Bool?
        init(call: Bool? = false) { self.call = call }
        func stop() { lock.withLock { playing = false } }
        func hangUp() { lock.withLock { call = false } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
        func isInACall() async -> Bool? { lock.withLock { call } }
    }

    @Test("a word said over a video and delivered long after it stopped was not said in silence", arguments: [
        (Duration.seconds(7), false), (.milliseconds(5_500), true),
    ])
    func deliveredLate(saidAgo: Duration, isQuiet: Bool) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, now: time.source.now)
        #expect(await !watch.wasQuiet())
        playback.stop()
        time.advance(by: .seconds(6))
        #expect(await watch.wasQuiet(since: time.source.now() - saidAgo) == isQuiet)
    }

    @Test("an answer that began as the sound stopped was not said in silence; the next one was", arguments: [
        (Duration.milliseconds(3_600) as Duration?, false), (.seconds(3), true), (nil, false),
    ])
    func aSoundThatJustStopped(saidAgo: Duration?, isQuiet: Bool) async {
        let time = ManualTimeSource(), playback = Playback(), watch = QuietWatch(playback, now: time.source.now)
        #expect(await !watch.wasQuiet())
        playback.stop()
        time.advance(by: .seconds(4))
        #expect(await watch.wasQuiet(since: saidAgo.map { time.source.now() - $0 }) == isQuiet)
    }

    /// Silences the playback it was given, and notes what it was asked.
    private actor Silencer: SoundSilencing {
        let playback: Playback, answers: SoundSilence
        private(set) var silent: [UUID] = [], back: [UUID] = []
        init(_ playback: Playback, _ answers: SoundSilence = .silent) { (self.playback, self.answers) = (playback, answers) }
        func silence(for question: UUID) async -> SoundSilence {
            silent.append(question)
            if answers == .silent { playback.stop() }
            return answers
        }
        func giveBack(after question: UUID) async { back.append(question) }
    }

    @Test("what was said before the sound was gone does not count, and what is said after does")
    func silenced() async {
        let time = ManualTimeSource(), playback = Playback(), silencer = Silencer(playback), id = UUID()
        let watch = QuietWatch(playback, silencer: silencer, for: id, now: time.source.now)
        #expect(await !watch.isPlaying())
        let gone = time.source.now()
        time.advance(by: .seconds(2))
        #expect(await !watch.wasQuiet(since: gone + .milliseconds(400)))
        #expect(await watch.wasQuiet(since: gone + .milliseconds(600)))
        #expect(await silencer.silent == [id])
        await watch.end()
        #expect(await silencer.back == [id])
    }

    @Test("the question is read out first, and only then is the sound taken away")
    func afterTheReading() async {
        let playback = Playback(), silencer = Silencer(playback), watch = QuietWatch(playback, silencer: silencer, isReading: true)
        #expect(await watch.isPlaying())
        #expect(await silencer.silent.isEmpty)
        #expect(await watch.isAboutToSilence)
        await watch.wasRead()
        #expect(await !watch.isPlaying())
        #expect(await silencer.silent.count == 1)
    }

    @Test("sound that is left says why", arguments: [(SoundSilence.inACall, AnswerSetAside.mayBeTheCall), (.impossible, .mayBeTheComputer)])
    func left(silence: SoundSilence, reason: AnswerSetAside) async {
        let playback = Playback(), silencer = Silencer(playback, silence), watch = QuietWatch(playback, silencer: silencer)
        #expect(await watch.isPlaying())
        #expect(await watch.wasQuiet(since: .now + .seconds(1)) == false)
        #expect(await watch.soundLeft == reason)
    }

    @Test("an answer may be from a call while one is heard, for as long as its echo, and when nobody can tell", arguments: [
        (true as Bool?, true, AnswerSetAside.mayBeTheCall), (nil, true, .mayBeTheComputer), (false, false, .mayBeTheComputer),
    ])
    func fromACall(call: Bool?, may: Bool, soundLeft: AnswerSetAside) async {
        let time = ManualTimeSource(), playback = Playback(call: call), watch = QuietWatch(playback, now: time.source.now)
        #expect(await watch.mayBeFromACall(since: time.source.now()) == may)
        #expect(await watch.soundLeft == soundLeft)
        playback.stop()
        playback.hangUp()
        time.advance(by: .seconds(1))
        #expect(await watch.mayBeFromACall(since: time.source.now() - .milliseconds(700)) == may, "begun as it ended")
        #expect(await watch.mayBeFromACall(since: nil) == may, "nobody knows when it began")
        #expect(await !watch.mayBeFromACall(since: time.source.now()))
        time.advance(by: .seconds(5))
        #expect(await !watch.mayBeFromACall(since: nil))
    }

    /// The other side says nothing just now, or comes out where the microphone does not hear it: it is a call all the same.
    @Test("whether it is a call is asked with no sound too", arguments: [(true as Bool?, true), (nil, true), (false, false)])
    func aSilentCall(call: Bool?, may: Bool) async {
        let time = ManualTimeSource(), playback = Playback(call: call), watch = QuietWatch(playback, now: time.source.now)
        playback.stop()
        #expect(await watch.wasQuiet(since: time.source.now()))
        #expect(await watch.mayBeFromACall(since: time.source.now()) == may)
    }

    @Test("a question nobody closed gives the sound back all the same")
    func lost() async {
        let playback = Playback(), silencer = Silencer(playback), id = UUID()
        do {
            let watch = QuietWatch(playback, silencer: silencer, for: id)
            await watch.start()
            #expect(await !watch.isPlaying())
        }
        #expect(await waitUntil { await silencer.back == [id] })
    }

    @Test("a sound never taken is not given back")
    func untouched() async {
        let playback = Playback(), silencer = Silencer(playback)
        playback.stop()
        let watch = QuietWatch(playback, silencer: silencer)
        #expect(await watch.wasQuiet())
        await watch.end()
        #expect(await silencer.silent.isEmpty)
        #expect(await silencer.back.isEmpty)
    }
}
