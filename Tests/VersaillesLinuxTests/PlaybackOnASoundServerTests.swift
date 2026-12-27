import CWinNative
import Foundation
import Synchronization
import Testing
import VersaillesPlatform
@testable import VersaillesLinux
@testable import VersaillesRuntime

/// Who plays and who hears, as a sound server with no device tells it, by programs that are started here. Only
/// `scripts/linux-sound-test.sh` turns it on, with a server of its own: these change its outputs.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SOUND_SERVER_TEST"] != nil), .serialized, .timeLimit(.minutes(1)))
struct PlaybackOnASoundServerTests {
    /// An output that nobody hears, and the one the computer uses.
    private final class Output {
        let name: String
        private let module: String

        init(_ name: String, shape: String = "speaker") throws {
            self.name = name
            module = try pactl("load-module", "module-null-sink", "sink_name=\(name)", "sink_properties=device.form_factor=\(shape)")
            _ = try pactl("set-default-sink", name)
            _ = try pactl("set-sink-mute", name, "0")
            _ = try pactl("set-sink-volume", name, "50%")
        }
        /// Only with nobody left in it: the server may fall when an output goes away under a program that is leaving.
        func unplug() throws { _ = try pactl("unload-module", module) }
    }

    /// Another program, until `end`.
    private final class Program {
        private let process = Process()

        /// `sound`: how loud, from 0 to 1. `native`: it talks to PipeWire itself.
        static func plays(_ sound: Float, as name: String = "Music", in output: String? = nil, role: String = "music", native: Bool = false) throws -> Program {
            let file = NSTemporaryDirectory() + "versailles-tone-\(Int(sound * 100)).wav"
            if !FileManager.default.fileExists(atPath: file) { try wave(sound).write(to: URL(fileURLWithPath: file)) }
            return native
                ? try Program("pw-play", (output.map { ["--target", $0] } ?? []) + ["-P", "{ application.name = \"\(name)\" }", file])
                : try Program("paplay", (output.map { ["--device=\($0)"] } ?? []) + ["--client-name=\(name)", "--property=application.process.binary=\(name)", "--property=media.role=\(role)", file])
        }

        static func hears(as name: String, from source: String? = nil) throws -> Program {
            try Program("parec", (source.map { ["--device=\($0)"] } ?? []) + ["--client-name=\(name)", "--property=application.process.binary=\(name)"])
        }

        private init(_ program: String, _ arguments: [String]) throws {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/" + program)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
        /// It would not hear a gentler one: it was started from a thread that blocks the signals, and so does it.
        func end() { kill(process.processIdentifier, SIGKILL) }

        /// A minute of a low tone, the two sides upside down of each other: together they would be silence.
        private static func wave(_ sound: Float) -> Data {
            let rate = 16_000, count = rate * 60
            var data = Data(capacity: 44 + count * 4)
            func number<Value: FixedWidthInteger>(_ value: Value) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            data.append(contentsOf: Array("RIFF".utf8)); number(UInt32(36 + count * 4)); data.append(contentsOf: Array("WAVEfmt ".utf8))
            number(UInt32(16)); number(UInt16(1)); number(UInt16(2)); number(UInt32(rate)); number(UInt32(rate * 4)); number(UInt16(4)); number(UInt16(16))
            data.append(contentsOf: Array("data".utf8)); number(UInt32(count * 4))
            for index in 0..<count {
                let sample = Int16(sound * 32_000 * sinf(Float(index) * 2 * .pi * 200 / Float(rate)))
                number(sample); number(-sample)
            }
            return data
        }
    }

    /// What the server lists by now.
    private func lists(_ count: Int) async throws {
        try await eventually("\(count) streams") { SoundProgram.all()?.count == count }
    }

    private func isAudible() -> Bool? { CoreAudioPlaybackProbe.anotherProcessIsAudible() }
    private func isInACall() -> Bool? { CoreAudioPlaybackProbe.isInACall() }

    @Test("Music is heard whichever way the program sends it, and is no call", arguments: [false, true])
    func music(native: Bool) async throws {
        let output = try Output("room")
        #expect(isAudible() == false && isInACall() == false)
        let music = try Program.plays(0.3, native: native)
        try await eventually("it plays") { isAudible() == true }
        #expect(CoreAudioPlaybackProbe.anotherProcessIsPlaying() == true)
        try await eventually("it is listened to") { SoundProgram.all()?.first?.isMeasured == true }
        #expect(isAudible() == true && isInACall() == false)
        let program = try #require(SoundProgram.all()?.first)
        #expect(program.pid != nil && program.path?.hasPrefix("/usr/bin/p") == true)
        music.end()
        try await lists(0)
        #expect(isAudible() == false)
        try output.unplug()
    }

    @Test("A program for calls that is open and sends nothing is no call, and is one as soon as somebody talks there")
    func quiet() async throws {
        let output = try Output("room")
        let idle = try Program.plays(0, as: "Discord")
        try await lists(1)
        #expect(isInACall() == false)
        #expect(isAudible() == false)
        let talk = try Program.plays(0.3, as: "Discord")
        try await lists(2)
        #expect(isInACall() == true)
        talk.end()
        try await eventually("it ended") { isInACall() == false }
        idle.end()
        try await lists(0)
        try output.unplug()
    }

    @Test("A program that plays and hears is on a call, also when nobody talks, and two programs are not")
    func call() async throws {
        let output = try Output("room"), microphone = try CaptureOnASoundServerTests.Microphone("one", hears: 0)
        try microphone.choose()
        let hears = try Program.hears(as: "Browser")
        let music = try Program.plays(0.3, as: "Music", native: true)
        try await lists(2)
        #expect(isInACall() == false)
        let plays = try Program.plays(0, as: "Browser")
        try await lists(3)
        #expect(isInACall() == true)
        // With no sound at all it is a call too.
        music.end()
        try await eventually("nobody talks") { isAudible() == false }
        #expect(isInACall() == true)
        for program in [hears, plays] { program.end() }
        try await lists(0)
        // Effects over all the sound record the computer and play it again: they hear nobody.
        let recorder = try Program.hears(as: "Effects", from: output.name + ".monitor"), effects = try Program.plays(0.3, as: "Effects")
        try await lists(1)
        #expect(isInACall() == false && isAudible() == true)
        for program in [recorder, effects] { program.end() }
        try await lists(0)
        try microphone.unplug()
        try output.unplug()
    }

    @Test("What is muted, at zero or in headphones is not in the room, and each program counts where it comes out")
    func outputs() async throws {
        let room = try Output("room"), ears = try Output("ears", shape: "headset")
        let music = try Program.plays(0.3, in: room.name)
        try await lists(1)
        #expect(isAudible() == true, "the headphones are the ones in use, and it plays in the other")
        let notice = try Program.plays(0.3, in: ears.name, role: "event")
        try await lists(2)
        #expect(isAudible() == true)
        notice.end()
        try await lists(1)
        _ = try pactl("set-sink-mute", room.name, "1")
        #expect(isAudible() == false && CoreAudioPlaybackProbe.anotherProcessIsPlaying() == true)
        _ = try pactl("set-sink-mute", room.name, "0")
        _ = try pactl("set-sink-volume", room.name, "0%")
        #expect(isAudible() == false)
        _ = try pactl("set-sink-volume", room.name, "50%")
        #expect(isAudible() == true)
        music.end()
        try await lists(0)
        let worn = try Program.plays(0.3, in: ears.name)
        try await lists(1)
        #expect(isAudible() == false)
        #expect(SystemSoundOutput().outputToLower() == nil)
        worn.end()
        try ears.unplug()
        try room.unplug()
    }

    private final class Told: Sendable { let elsewhere = Mutex<Bool?>(nil) }

    /// What the microphone is compared with is the output in use: the rest has to be told apart.
    @Test("The microphone knows when something comes out in the room through another output")
    func elsewhere() async throws {
        let other = try Output("other"), room = try Output("room"), microphone = try CaptureOnASoundServerTests.Microphone("one", hears: 0)
        try microphone.choose()
        let told = Told()
        let calls = versailles_linux_audio_calls(on_open: { _ in }, on_block: { _, _, _, _, _, _, elsewhere, _, context in
            Unmanaged<Told>.fromOpaque(context!).takeUnretainedValue().elsewhere.withLock { $0 = elsewhere != 0 }
        }, on_moved: { _, _ in }, on_end: { _, _ in })
        let input = withUnsafePointer(to: calls) { versailles_linux_audio_input_start($0, Unmanaged.passUnretained(told).toOpaque()) }
        func says(_ expected: Bool, _ what: Comment) async throws { try await eventually(what) { told.elsewhere.withLock { $0 } == expected } }
        try await says(false, "nothing plays")
        let music = try Program.plays(0.3, in: room.name)
        try await lists(1)
        try await Task.sleep(for: .milliseconds(200))
        try await says(false, "it plays in the output in use")
        let call = try Program.plays(0.3, as: "Browser", in: other.name)
        try await says(true, "it plays in the other")
        _ = try pactl("set-sink-mute", other.name, "1")
        try await says(false, "the other is muted")
        _ = try pactl("set-sink-mute", other.name, "0")
        try await says(true, "and no longer")
        for program in [music, call] { program.end() }
        try await says(false, "both ended")
        // It may have said something a moment ago.
        let quiet = try Program.plays(0, as: "Browser", in: other.name)
        try await says(true, "it is open in the other, and sends nothing")
        quiet.end()
        try await says(false, "it ended too")
        try await lists(0)
        versailles_win_audio_input_stop(input)
        try microphone.unplug()
        for output in [room, other] { try output.unplug() }
    }

    @Test("The microphone knows what came out while somebody spoke, and that ends as soon as the sound is silenced")
    func cameOut() async throws {
        let room = try Output("room"), one = try CaptureOnASoundServerTests.Microphone("one", hears: 0), microphone = RoomMicrophone()
        try one.choose()
        let opened = microphone.start(rate: 16_000, channels: 1, onChunk: { _, _, _, _, _, _, _ in }, onError: { _, _, _ in },
                                      context: Unmanaged.passUnretained(microphone).toOpaque())
        let id = try #require(opened)
        /// As of a word that lasted half a second and ended just now.
        func came() -> Bool? {
            let now = WindowsAudioInput.hostTimeNanos() - 200_000_000
            return microphone.played?.cameOut(from: now - 500_000_000, to: now)
        }
        try await eventually("nothing plays") { came() == false }
        let music = try Program.plays(0.3)
        try await eventually("it plays") { came() == true }
        try await Task.sleep(for: .seconds(1))
        #expect(came() == true)
        let silenced = ContinuousClock.now
        _ = try pactl("set-sink-volume", room.name, "0%")
        try await eventually("it is silenced") { came() == false }
        let took = ContinuousClock.now - silenced
        #expect(took > .milliseconds(900) && took < .milliseconds(2_500), "\(took)")
        _ = try pactl("set-sink-volume", room.name, "50%")
        try await eventually("it is back") { came() == true }
        // The music plays on, and the server takes away what it was listened to with.
        let listened = try pactl("list", "source-outputs").components(separatedBy: "Source Output #").first { $0.contains("\"Own sound\"") }
        let number = try #require(listened?.split(separator: "\n").first { $0.contains("object.id = ") }?.filter(\.isNumber))
        let destroys = try Process.run(URL(fileURLWithPath: "/usr/bin/pw-cli"), arguments: ["destroy", number])
        destroys.waitUntilExit()
        try await eventually("nobody knows what plays") { came() == nil }
        music.end()
        try await eventually("it ended") { came() == false }
        try await lists(0)
        microphone.stop(id)
        try one.unplug()
        try room.unplug()
    }

    @Test("An output taken to nothing comes back with each side as loud as it was")
    func balance() async throws {
        let room = try Output("room"), output = SystemSoundOutput()
        _ = try pactl("set-sink-volume", room.name, "60%", "30%")
        /// What each side shows, in percent: the server rounds the last digits of the quieter one.
        func sides() throws -> [Int] {
            try pactl("get-sink-volume", room.name).split(separator: " ").filter { $0.hasSuffix("%") }.compactMap { Int($0.dropLast()) }
        }
        #expect(try sides() == [60, 30])
        let id = try #require(output.outputToLower())
        let volume = try #require(output.volume(of: id))
        #expect(abs(volume - 0.6) < 0.01)
        #expect(output.setVolume(0, of: id) && output.volume(of: id) == 0)
        #expect(output.outputToLower() == id, "it is not muted")
        #expect(output.setVolume(volume, of: id))
        #expect(try sides() == [60, 30])
        #expect(output.volume(of: "none") == nil && !output.setVolume(1, of: "none"))
        try room.unplug()
    }

    @Test("Under a question the music goes away whole and comes back as it was, what the person does to the volume stays, and a call is left alone")
    func silence() async throws {
        let room = try Output("room"), record = "dev.versailles.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: record))
        defer { defaults.removePersistentDomain(forName: record) }
        func app() -> ListeningVolume {
            ListeningVolume(output: SystemSoundOutput(), anotherAppIsAudible: { CoreAudioPlaybackProbe.anotherProcessIsPlaying() },
                            isInACall: { CoreAudioPlaybackProbe.isInACall() }, isEnabled: { false }, record: .kept(in: defaults))
        }
        func shown() throws -> String { try pactl("get-sink-volume", room.name) }
        let before = try shown(), question = UUID(), volume = app()
        let music = try Program.plays(0.3, native: true)
        try await lists(1)
        #expect(await volume.silence(for: question) == .silent)
        #expect(isAudible() == false && SystemSoundOutput().volume(of: room.name) == 0)
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(try shown() == before && isAudible() == true)

        // The person turns it up in the middle.
        #expect(await volume.silence(for: question) == .silent)
        _ = try pactl("set-sink-volume", room.name, "35%")
        let chosen = try shown()
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(try shown() == chosen)

        // The app is gone while there is no sound, and is opened again.
        #expect(await app().silence(for: question) == .silent)
        #expect(try shown() != chosen)
        let next = app()
        next.recover()
        await next.settled()
        #expect(try shown() == chosen)

        let microphone = try CaptureOnASoundServerTests.Microphone("one", hears: 0)
        try microphone.choose()
        let call = [try Program.plays(0, as: "Browser"), try Program.hears(as: "Browser")]
        try await lists(3)
        #expect(await volume.silence(for: question) == .inACall)
        #expect(try shown() == chosen)
        for program in call + [music] { program.end() }
        try await lists(0)
        try microphone.unplug()
        try room.unplug()
    }

    /// Last in the file, as the server is held still.
    @Test("With a server that stopped nobody knows, and it is said soon")
    func frozen() async throws {
        let server = try #require(ProcessInfo.processInfo.environment["VERSAILLES_SOUND_SERVER_PID"].flatMap { pid_t($0) })
        let room = try Output("room"), music = try Program.plays(0.3)
        try await lists(1)
        kill(server, SIGSTOP)
        let began = ContinuousClock.now
        let call = await LinuxMedia().isInACall(), sound = await LinuxMedia().isAnySoundPlaying()
        let took = ContinuousClock.now - began
        kill(server, SIGCONT)
        #expect(call == nil && sound == nil)
        #expect(took < .seconds(6), "\(took)")
        try await eventually("it is back") { isAudible() == true }
        music.end()
        try await lists(0)
        try room.unplug()
    }
}
