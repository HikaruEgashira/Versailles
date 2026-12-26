import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesLinux

/// The capture as the app has it, over a sound server with no device and microphones made here. Only `scripts/linux-sound-test.sh`
/// turns it on, with a server of its own: these change the microphone the person chose.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SOUND_SERVER_TEST"] != nil), .serialized, .timeLimit(.minutes(1)))
struct CaptureOnASoundServerTests {
    /// A microphone that hears the same sample all the time.
    final class Microphone: @unchecked Sendable {
        let name: String
        private let file: String, module: String
        private let isOver = OSAllocatedUnfairLock(initialState: false)

        init(_ name: String, hears sample: Int16) throws {
            self.name = name
            file = NSTemporaryDirectory() + "versailles-\(name)-\(ProcessInfo.processInfo.processIdentifier)"
            module = try pactl("load-module", "module-pipe-source", "source_name=\(name)", "file=\(file)", "format=s16le", "rate=16000", "channels=1")
            let file = file, isOver = isOver
            Thread.detachNewThread {
                signal(SIGPIPE, SIG_IGN)
                let output = open(file, O_WRONLY), piece = [Int16](repeating: sample, count: 160)
                var next = WindowsAudioInput.hostTimeNanos()
                while !isOver.withLock({ $0 }), write(output, piece, 320) > 0 {
                    next += 10_000_000
                    let now = WindowsAudioInput.hostTimeNanos()
                    if next > now { Thread.sleep(forTimeInterval: Double(next - now) / 1e9) }
                }
                close(output)
            }
        }

        /// The sound server gives a new one the mute that another test left.
        func choose() throws {
            _ = try pactl("set-default-source", name)
            _ = try pactl("set-source-mute", name, "0")
        }
        func unplug() throws {
            isOver.withLock { $0 = true }
            _ = try pactl("unload-module", module)
            unlink(file)
        }
    }

    private static func samples(_ chunk: AudioChunk) -> [Int16] { chunk.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } }

    /// Between two words the person chooses another microphone, and then unplugs it.
    @Test func theSameListeningGoesOnWithAnotherMicrophone() async throws {
        let one = try Microphone("one", hears: 1_000), other = try Microphone("other", hears: 4_000)
        try one.choose()
        let input = WindowsAudioInput()
        var step = 0, last: UInt64 = 0, longest: UInt64 = 0
        for try await chunk in try await input.start(AudioInputConfiguration(voiceProcessing: false)) {
            #expect(chunk.hostTimeNanos > last, "the line of time never goes back")
            if last != 0, step < 2 { longest = max(longest, chunk.hostTimeNanos - last) }
            last = chunk.hostTimeNanos
            let heard = Self.samples(chunk).suffix(16), hears = { (sample: Int16) in heard.allSatisfy { abs($0 - sample) < 100 } }
            switch step {
            case 0 where hears(1_000):
                step = 1
                try other.choose()
            case 1 where hears(4_000):
                step = 2
                try other.unplug()
            case 2 where hears(1_000): step = 3
            default: break
            }
            if step == 3 { break }
        }
        #expect(step == 3)
        #expect(longest < 40_000_000, "nothing is lost when the person chooses another")
        #expect(input.latency > .zero && input.latency < .milliseconds(100))
        await input.stop()
        try one.unplug()
    }

    /// The person goes back and forth in the menu of the sound: each one works, and none is given up.
    @Test func choosingAgainAndAgainEndsNothing() async throws {
        let microphones = [try Microphone("one", hears: 1_000), try Microphone("other", hears: 4_000)]
        try microphones[0].choose()
        let input = WindowsAudioInput()
        var changes = 0
        for try await chunk in try await input.start(AudioInputConfiguration(voiceProcessing: false)) {
            guard Self.samples(chunk).suffix(16).allSatisfy({ abs($0 - (changes % 2 == 0 ? 1_000 : 4_000)) < 100 }) else { continue }
            if changes == 6 { break }
            changes += 1
            try microphones[changes % 2].choose()
        }
        #expect(changes == 6)
        await input.stop()
        for microphone in microphones { try microphone.unplug() }
    }

    @Test func aMicrophoneThatIsMutedOrMissingIsSaid() async throws {
        let one = try Microphone("one", hears: 1_000)
        try one.choose()
        _ = try pactl("set-source-mute", one.name, "1")
        #expect(await why() == "O microfone está no mudo. Ative o microfone no sistema.")
        try one.unplug()
        #expect(await why()?.hasPrefix("Nenhum microfone encontrado.") == true)
    }

    /// The sound server stops answering in the middle of a reply.
    @Test func aReplyStopsWithAServerThatDoesNotAnswer() async throws {
        let server = try #require(ProcessInfo.processInfo.environment["VERSAILLES_SOUND_SERVER_PID"].flatMap { pid_t($0) })
        let sink = try pactl("load-module", "module-null-sink", "sink_name=deaf"), speakers = WindowsAudioOutput()
        let (sound, more) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let piece = AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                               data: Data(count: 32_000), hostTimeNanos: 0)
        for _ in 0..<10 { more.yield(piece) }
        more.finish()
        let reply = Task { try await speakers.play(sound) }
        try await eventually("it plays") { await speakers.isPlaying }
        try await Task.sleep(for: .milliseconds(300))
        kill(server, SIGSTOP)
        // More than what waits in the speakers: the next piece is on its way, and stays there.
        try await Task.sleep(for: .milliseconds(600))
        let began = ContinuousClock.now
        await speakers.stop()
        let took = ContinuousClock.now - began
        kill(server, SIGCONT)
        #expect(took < .seconds(2) && took > .milliseconds(500), "\(took)")
        try await reply.value
        _ = try pactl("unload-module", sink)
    }

    private func why() async -> String? {
        let input = WindowsAudioInput()
        do {
            _ = try await input.start(AudioInputConfiguration(voiceProcessing: false))
            await input.stop()
            return nil
        } catch { return LinuxSpeech.whyItFailed(error, preferredLanguages: ["pt-BR"]) }
    }

    /// Not a rule: the number to compare. From the press until the first sound reaches the app, with a session ready as between two requests.
    @Test func fromThePressToTheFirstSound() async throws {
        let one = try Microphone("one", hears: 1_000)
        try one.choose()
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        assembly.voiceModels = bench.voice
        await assembly.start()
        var times: [Double] = []
        for _ in 0..<20 {
            var sound = assembly.microphone.level.makeAsyncIterator()
            let press = ContinuousClock.now
            assembly.heard(.hotkeyPressed)
            _ = await sound.next()
            times.append((ContinuousClock.now - press) / .milliseconds(1))
            await assembly.endListening()
            await assembly.stopListening()
            try await Task.sleep(for: .milliseconds(100))
        }
        times.sort()
        print("press to first sound, \(times.count) runs: middle \(times[times.count / 2]) ms, least \(times[0]) ms, most \(times[times.count - 1]) ms")
        await assembly.stop()
        try one.unplug()
    }
}

func pactl(_ arguments: [String]) throws -> String {
    let program = Process(), output = Pipe()
    program.executableURL = URL(fileURLWithPath: "/usr/bin/pactl")
    program.arguments = arguments
    program.standardOutput = output
    try program.run()
    let said = output.fileHandleForReading.readDataToEndOfFile()
    program.waitUntilExit()
    guard program.terminationStatus == 0 else { throw VersaillesError.system(operation: "pactl", code: program.terminationStatus) }
    return String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func pactl(_ arguments: String...) throws -> String { try pactl(arguments) }
