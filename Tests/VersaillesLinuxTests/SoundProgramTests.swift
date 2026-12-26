import CWinNative
import Testing
import VersaillesPlatform
@testable import VersaillesLinux

/// What the streams that the sound server lists say about the room, with no sound server.
@Suite("Who plays and who is on a call")
struct SoundProgramTests {
    private static func plays(pid: Int32? = nil, box: String? = nil, _ name: String? = nil, binary: String? = nil) -> SoundProgram {
        SoundProgram(pid: pid, box: box, binary: binary, name: name)
    }

    private static func hears(pid: Int32? = nil, box: String? = nil, _ name: String? = nil, binary: String? = nil) -> SoundProgram {
        SoundProgram(isCapturing: true, pid: pid, box: box, binary: binary, name: name)
    }

    private func measured(_ program: SoundProgram, isSound: Bool) -> SoundProgram {
        var program = program
        (program.isMeasured, program.isSound) = (true, isSound)
        return program
    }

    @Test("A server that does not answer is never a no")
    func unknown() {
        #expect(CoreAudioPlaybackProbe.isInACall(nil) == nil)
        #expect(CoreAudioPlaybackProbe.isAudible(nil) == nil)
        #expect(CoreAudioPlaybackProbe.isMediaPlaying(nil) == nil)
        #expect(CoreAudioPlaybackProbe.isInACall([]) == false && CoreAudioPlaybackProbe.isAudible([]) == false)
    }

    @Test("A sound that says it is only a notice is heard like any other, and is nothing to pause")
    func notice() {
        var notice = Self.plays(pid: 10, "Desktop")
        notice.isWarning = true
        #expect(CoreAudioPlaybackProbe.isAudible([notice]) == true && CoreAudioPlaybackProbe.isMediaPlaying([notice]) == false)
    }

    @Test("Music with a recorder open is no call, and a program that does both is one, also while nobody talks")
    func bothOpen() {
        let music = Self.plays(pid: 10, "Music", binary: "music"), recorder = Self.hears(pid: 20, "Recorder", binary: "recorder")
        #expect(CoreAudioPlaybackProbe.isInACall([music]) == false)
        #expect(CoreAudioPlaybackProbe.isInACall([recorder]) == false)
        #expect(CoreAudioPlaybackProbe.isInACall([music, recorder]) == false)
        var other = measured(Self.plays(pid: 20, "Recorder"), isSound: false)
        #expect(CoreAudioPlaybackProbe.isInACall([music, recorder, other]) == true)
        other.isRunning = false
        #expect(CoreAudioPlaybackProbe.isInACall([other, recorder]) == true)
    }

    @Test("A browser that plays in one process and hears in another is one program", arguments: [
        (hears(pid: 11, "Browser input", binary: "browser"), plays(pid: 12, "Browser", binary: "browser")),
        (hears(pid: 11, "Browser"), plays(pid: 12, "Browser")),
        // Both have the number 2 in there, and so does everybody else.
        (hears(box: "org.example.Browser", "input"), plays(box: "org.example.Browser", "Browser")),
    ])
    func twoProcesses(_ one: SoundProgram, _ other: SoundProgram) {
        #expect(CoreAudioPlaybackProbe.isInACall([one, other]) == true)
        #expect(CoreAudioPlaybackProbe.isInACall([other, one]) == true)
    }

    @Test("What the system says of two processes tells that they are one program")
    func sameApplication() {
        var one = Self.hears(pid: 11, "input"), other = Self.plays(pid: 12, "Browser")
        #expect(CoreAudioPlaybackProbe.isInACall([one, other]) == false)
        (one.path, other.path) = ("/opt/browser/browser", "/opt/browser/browser")
        #expect(CoreAudioPlaybackProbe.isInACall([one, other]) == true)
        (one.path, one.application, other.application) = ("/opt/browser/helper", "app-gnome-browser-11.scope", "app-gnome-browser-11.scope")
        #expect(CoreAudioPlaybackProbe.isInACall([one, other]) == true)
    }

    @Test("Two boxes are two programs, and so are a box and what is out of it")
    func boxes() {
        let recorder = Self.hears(box: "org.example.Recorder", "Audio", binary: "app")
        #expect(CoreAudioPlaybackProbe.isInACall([recorder, Self.plays(box: "org.example.Music", "Audio", binary: "app")]) == false)
        #expect(CoreAudioPlaybackProbe.isInACall([recorder, Self.plays(pid: 12, "Audio", binary: "app")]) == false)
    }

    @Test("A program for calls that plays is a call without a microphone, and one that is only open is none", arguments: [
        plays(pid: 5, "WEBRTC VoiceEngine", binary: "Discord"), plays(box: "com.discordapp.Discord"), plays(box: "us.zoom.Zoom", "ZOOM VoiceEngine"),
        plays(pid: 5, "Slack"), plays(pid: 5, binary: "teams-for-linux"), plays(pid: 5, "Element"), plays(box: "org.telegram.desktop"),
    ])
    func callPrograms(_ program: SoundProgram) {
        #expect(CoreAudioPlaybackProbe.isInACall([program]) == true)
        #expect(CoreAudioPlaybackProbe.waitsToBeMeasured([program]))
        #expect(CoreAudioPlaybackProbe.isInACall([measured(program, isSound: true)]) == true)
        #expect(!CoreAudioPlaybackProbe.waitsToBeMeasured([measured(program, isSound: true)]))
        #expect(CoreAudioPlaybackProbe.isInACall([measured(program, isSound: false)]) == false)
        #expect(CoreAudioPlaybackProbe.isMediaPlaying([program]) == false)
    }

    @Test("A name that only has one of those words in it is another program", arguments: ["Zoomer", "Slackware", "Elementary Music", "Signals"])
    func nearMiss(_ name: String) {
        #expect(CoreAudioPlaybackProbe.isInACall([Self.plays(pid: 5, name)]) == false)
        #expect(CoreAudioPlaybackProbe.isMediaPlaying([Self.plays(pid: 5, name)]) == true)
    }

    @Test("Who plays while somebody hears, and does not say who it is, may be on a call")
    func nameless() {
        #expect(CoreAudioPlaybackProbe.isInACall([Self.plays(), Self.hears(pid: 5, "Recorder")]) == nil)
        #expect(CoreAudioPlaybackProbe.isInACall([Self.plays(pid: 5, "Music"), Self.hears()]) == nil)
        #expect(CoreAudioPlaybackProbe.isInACall([Self.plays()]) == false)
    }

    @Test("Only what comes out in the room is heard, and what is open and quiet is not")
    func room() {
        var music = Self.plays(pid: 5, "Music")
        #expect(CoreAudioPlaybackProbe.isAudible([music]) == true)
        #expect(CoreAudioPlaybackProbe.isAudible([measured(music, isSound: false)]) == false)
        music.isInTheRoom = false
        #expect(CoreAudioPlaybackProbe.isAudible([music]) == false)
        #expect(CoreAudioPlaybackProbe.isAudible([music, Self.plays(pid: 6, "Video")]) == true)
        (music.isInTheRoom, music.isRunning) = (true, false)
        #expect(CoreAudioPlaybackProbe.isAudible([music]) == false)
        #expect(CoreAudioPlaybackProbe.isAudible([Self.hears(pid: 7, "Recorder")]) == false)
    }

    @Test("Headphones are what is in somebody's ears, and not a kit for the car or for the table")
    func worn() {
        func isWorn(_ port: Port, _ name: String? = nil, _ shape: String? = nil) -> Bool { versailles_linux_is_worn(port.rawValue, name, shape) != 0 }
        #expect(isWorn(.headphones, "analog-output-headphones") && isWorn(.headset) && isWorn(.handset) && isWorn(.earpiece))
        #expect(!isWorn(.speaker, "analog-output-speaker", "headset") && !isWorn(.hdmi) && !isWorn(.handsFree, "headset-output"))
        // Bluetooth and USB say it in their name or in what they are.
        #expect(isWorn(.bluetooth, "headset-output") && isWorn(.bluetooth, "headphone-output") && isWorn(.usb, nil, "headset") && isWorn(.unknown, nil, "headphone"))
        #expect(!isWorn(.bluetooth, "speaker-output", "speaker") && !isWorn(.bluetooth, nil, "hands-free") && !isWorn(.unknown))
    }

    /// `pa_device_port_type`.
    private enum Port: Int32 {
        case unknown = 0, speaker = 2, headphones = 3, headset = 6, handset = 7, earpiece = 8, hdmi = 10, usb = 14, bluetooth = 15, handsFree = 17
    }

    @Test("The application a process was opened as is read from where the system put it")
    func scope() {
        #expect(applicationScope(in: "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-browser-4242.scope\n") == "app-gnome-browser-4242.scope")
        #expect(applicationScope(in: "0::/user.slice/user-1000.slice/session-2.scope\n") == nil)
        #expect(applicationScope(in: "") == nil)
    }
}
