import Foundation
import Testing
import VersaillesCore
@testable import VersaillesWindows

/// The loopback and the output, with devices of the test. The rented machine has no sound card: a real capture is
/// for a PC that has one (`versailles-win hear-output`).
@Suite("what this computer plays")
struct WindowsLoopbackTests {
    private typealias Probe = CoreAudioPlaybackProbe

    @Test func headphonesAndMuteAreNotSoundTheMicrophoneHears() {
        let speakers = Probe.PlayedStream(pid: 1), ears = Probe.PlayedStream(pid: 2, isHeadphones: true), muted = Probe.PlayedStream(pid: 3, isMuted: true)
        #expect(Probe.isAudible([speakers]) == true)
        #expect(Probe.isAudible([ears]) == false)
        #expect(Probe.isAudible([muted]) == false)
        #expect(Probe.isAudible([Probe.PlayedStream(pid: 1, isQuiet: true)]) == false)
        #expect(Probe.isAudible([]) == false)
        #expect(Probe.isAudible(nil) == nil)
    }

    /// The page of a call may have the microphone closed, and Windows does not say who is connected to somebody.
    @Test("what plays in a browser may be a call, while it can be heard in the room", arguments: [
        ([#"C:\Program Files\Google\Chrome\Application\chrome.exe"#], true as Bool?, nil as Bool?),
        ([#"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#], nil, nil),
        ([#"C:\Program Files\Mozilla Firefox\firefox.exe"#], false, false),
        ([#"C:\Spotify\Spotify.exe"#], true, false), ([], true, false), ([nil], true, false),
        ([#"C:\Apps\ms-teams.exe"#], false, true), ([#"C:\Chrome\chrome.exe"#, #"C:\Apps\Zoom.exe"#], true, true),
    ] as [([String?], Bool?, Bool?)])
    func whatMayBeACall(playing: [String?], isAudible: Bool?, isInACall: Bool?) {
        #expect(Probe.isInACall(playing: playing, isAudible: { isAudible }) == isInACall)
    }

    /// One output that does not say what plays on it says nothing of the others.
    @Test func anOutputThatCannotBeRead() {
        let unread = Probe.PlayedStream(pid: 0, isUnreadable: true), quiet = Probe.PlayedStream(pid: 1, isQuiet: true)
        #expect(Probe.isAudible([quiet, unread]) == nil, "it may be playing")
        #expect(Probe.isAudible([unread, .init(pid: 2)]) == true, "and another is")
        for isUnheard in [Probe.PlayedStream(pid: 0, isHeadphones: true, isUnreadable: true), .init(pid: 0, isMuted: true, isUnreadable: true)] {
            #expect(Probe.isAudible([quiet, isUnheard]) == false, "whatever it plays, nobody here hears it")
        }
        #expect(Probe.isAudible([.init(pid: 0, isQuiet: true)]) == false, "its level says that nothing comes out")
    }

    /// The usual output muted, or worn, says nothing of another loudspeaker.
    @Test func silenceIsOfEveryOutput() {
        let screen = Probe.PlayedStream(pid: 4, isUsual: false)
        for usual in [Probe.PlayedStream(pid: 2, isHeadphones: true), .init(pid: 3, isMuted: true), .init(pid: 5, isQuiet: true)] {
            #expect(Probe.isAudible([usual, screen]) == true)
            #expect(Probe.isAudible([screen, usual]) == true)
            #expect(!Probe.playsElsewhere([usual]))
            #expect(Probe.playsElsewhere([usual, screen]), "and the loopback does not hear it")
        }
        #expect(Probe.isAudible([.init(pid: 4, isHeadphones: true, isUsual: false), .init(pid: 5, isMuted: true)]) == false)
        #expect(!Probe.playsElsewhere([.init(pid: 4, isHeadphones: true, isUsual: false), .init(pid: 5, isMuted: true, isUsual: false)]))
        #expect(Probe.playsElsewhere([.init(pid: 4, isQuiet: true, isUsual: false)]), "it may have spoken a moment ago")
        #expect(Probe.playsElsewhere(nil), "nobody can tell")
    }

    @Test func aHoleInTheLoopbackIsFilledWithSilence() throws {
        let capture = WindowsLoopbackCapture(device: NativeLoopback(
            hasOutput: { true }, start: { _, _, _ in UnsafeMutableRawPointer(bitPattern: 1) }, stop: { _ in }))
        let heard = OSAllocatedUnfairLock(initialState: [(PlayedAudio, Double)]())
        _ = try capture.open(onAudio: { audio, time in heard.withLock { $0.append((audio, time)) } }, onStop: { _ in })
        let tone = [Float](repeating: 0.2, count: 160)
        tone.withUnsafeBufferPointer { left in
            capture.take(left: left.baseAddress!, right: left.baseAddress!, frames: 160, firstAt: 1)
            capture.take(left: left.baseAddress!, right: left.baseAddress!, frames: 160, firstAt: 1.05)
        }
        let pieces = heard.withLock { $0 }
        #expect(pieces.count == 3)
        #expect(pieces[1].0.hasSound == false)
        #expect(pieces[1].0.frames == 640, "50 ms at 16 kHz, minus the 10 ms already given")
        #expect(abs(pieces[1].1 - 1.01) < 0.001)
        #expect(pieces[2].0.hasSound)
    }

    @Test func withoutAnOutputTheFilterMayNotCapture() {
        let capture = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { false }, start: { _, _, _ in nil }, stop: { _ in }))
        #expect(!SystemAudioReference.Driver.windows(capture).mayCapture())
        #expect(throws: VersaillesError.self) {
            _ = try capture.open(onAudio: { _, _ in }, onStop: { _ in })
        }
    }

    /// Without a choice of the person, the sound only goes down when the filter cannot hear what plays.
    @Test func theSoundOnlyGoesDownWhenTheFilterCannotHearWhatPlays() throws {
        let suite = "Versailles.WindowsLoopbackTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let heard = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { true }, start: { _, _, _ in nil }, stop: { _ in }))
        let unheard = WindowsLoopbackCapture(device: NativeLoopback(hasOutput: { false }, start: { _, _, _ in nil }, stop: { _ in }))
        #expect(!ListeningVolume.rule(defaults: defaults,
                                      separatesVoice: { SystemAudioReference.Driver.windows(heard).mayCapture() })())
        #expect(ListeningVolume.rule(defaults: defaults,
                                     separatesVoice: { SystemAudioReference.Driver.windows(unheard).mayCapture() })())
        defaults.set(true, forKey: ListeningVolume.enabledKey)
        #expect(ListeningVolume.rule(defaults: defaults,
                                     separatesVoice: { SystemAudioReference.Driver.windows(heard).mayCapture() })(),
                "the person's choice rules")
    }

    @Test func theHearReportSaysWhatItHeard() {
        #expect(WindowsLoopbackHear.line(.init(heardSound: true, seconds: 3, loudest: 0.25, why: nil))
            == "ouvi som, por 3.0 s, com volume 0.250")
        #expect(WindowsLoopbackHear.line(.init(heardSound: false, seconds: 3, loudest: 0, why: nil))
            .hasPrefix("ouvi só silêncio"))
        #expect(WindowsLoopbackHear.line(.init(heardSound: false, seconds: 0, loudest: 0, why: "no output to listen to"))
            .contains("não ouvi"))
    }
}
