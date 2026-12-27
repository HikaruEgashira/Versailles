import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesLinux

@Suite struct RoomMicrophoneTests {
    /// The real microphone, and what it was asked.
    private final class Real: @unchecked Sendable {
        var opened = 0, closed: [Int] = [], isMuted = false
        /// Told while it closes: what was still on the way.
        var last: Int16?
        private var calls = versailles_linux_audio_calls(), context: UnsafeMutableRawPointer?

        var device: RoomMicrophone.Device {
            .init(start: { [self] in
                      (calls, context) = ($0, $1)
                      opened += 1
                      return UnsafeMutableRawPointer(bitPattern: opened)
                  },
                  latency: { _ in 30_000_000 }, isMuted: { [self] _ in isMuted },
                  stop: { [self] in
                      if let last { hears(last, at: 99) }
                      closed.append(Int(bitPattern: $0))
                      end(VERSAILLES_WIN_AUDIO_ERR_NONE)
                  })
        }

        func opens() { calls.on_open(context) }
        func hears(_ sample: Int16, at moment: UInt64 = 0, over loudspeaker: Int32 = 0) {
            calls.on_block([Int16](repeating: sample, count: PlayedSound.block), nil, nil, 1, loudspeaker, loudspeaker == 0 ? 0 : 1, 0, moment, context)
        }
        func moves() { calls.on_moved(40_000_000, context) }
        func end(_ why: Int) {
            guard let context else { return }
            self.context = nil
            calls.on_end(Int32(why), context)
        }
    }

    private final class Ear {
        var heard: [Int16] = [], moments: [UInt64] = [], errors: [Int32] = []
        var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    }

    private func listen(_ ear: Ear, to room: RoomMicrophone) -> NativeMicrophone.Handle? {
        room.start(rate: 16_000, channels: 1, onChunk: { samples, count, _, _, _, endedAt, context in
            let ear = Unmanaged<Ear>.fromOpaque(context!).takeUnretainedValue()
            for block in stride(from: 0, to: Int(count), by: PlayedSound.block) { ear.heard.append(samples![block]) }
            ear.moments.append(endedAt)
        }, onError: { code, _, context in Unmanaged<Ear>.fromOpaque(context!).takeUnretainedValue().errors.append(code) }, context: ear.context)
    }

    @Test func itOpensOnceForAllAndClosesWithTheLast() throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear(), request = Ear()
        let one = try #require(listen(name, to: room))
        real.hears(1, at: 16)
        let other = try #require(listen(request, to: room))
        real.hears(2, at: 32)
        #expect(room.latency(one) == 30_000_000 && room.latency(other) == 30_000_000)
        room.stop(one)
        real.hears(3, at: 48)
        #expect(name.heard == [1, 2] && request.heard == [2, 3])
        // Each piece has the moment of the device, and not the one it arrived.
        #expect(name.moments == [16, 32] && request.moments == [32, 48])
        #expect(real.opened == 1 && real.closed.isEmpty)
        room.stop(other)
        #expect(real.closed == [1] && room.latency(other) == 0)
        room.stop(try #require(listen(name, to: room)))
        #expect(real.opened == 2 && real.closed == [1, 2])
    }

    /// The person chose another one, or unplugged this one: it goes on with the other, and nobody has to open it again.
    @Test func anotherMicrophoneIsTheSameListening() throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear()
        let one = try #require(listen(name, to: room))
        real.hears(1)
        real.moves()
        real.hears(2)
        #expect(name.heard == [1, 2] && name.errors.isEmpty && real.opened == 1)
        room.stop(one)
    }

    /// None works any more: who comes next opens it again.
    @Test func whoComesNextOpensTheOneThatEnded() throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear(), request = Ear()
        let one = try #require(listen(name, to: room))
        real.end(VERSAILLES_WIN_AUDIO_ERR_DISCONNECTED)
        #expect(name.errors == [8])
        let other = try #require(listen(request, to: room))
        #expect(real.opened == 2)
        real.hears(5)
        #expect(name.heard.isEmpty && request.heard == [5])
        room.stop(one)
        #expect(real.closed == [1])
        room.stop(other)
        #expect(real.closed == [1, 2])
    }

    /// The end of what the person said is on the way when they let go, or waits for what plays.
    @Test func whatWasSaidUntilTheStopIsHeard() throws {
        let real = Real(), room = RoomMicrophone(real.device), request = Ear()
        real.last = 7
        let one = try #require(listen(request, to: room))
        for sample in 1...6 { real.hears(Int16(sample), at: UInt64(sample), over: 1) }
        #expect(request.heard.count == 6 - CleanSpeech.ahead)
        room.stop(one)
        #expect(request.heard.count == 7 && request.moments.last == 99)
    }

    /// The name goes on being listened to: the request that ends waits a moment for what it said over a film.
    @Test func whoLeavesTheOthersHearsWhatItSaidUntilThen() async throws {
        let real = Real(), room = RoomMicrophone(real.device), name = Ear(), request = Ear()
        let one = try #require(listen(name, to: room)), other = try #require(listen(request, to: room))
        let now = WindowsAudioInput.hostTimeNanos()
        real.hears(1, at: now, over: 1)
        #expect(request.heard.isEmpty)
        // A thread of its own, as the real one: the stop holds the one of this test.
        let (spoken, end) = AsyncStream<Void>.makeStream()
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.05)
            for block in 1...20 { real.hears(2, at: now + UInt64(block) * 16_000_000, over: 1) }
            end.finish()
        }
        let began = ContinuousClock.now
        room.stop(other)
        #expect(request.moments.contains { $0 > now } && ContinuousClock.now - began < .milliseconds(190))
        // The real one closes only after its thread said all it had.
        for await _ in spoken {}
        room.stop(one)
    }

    @Test func aRequestIsToldThatTheMicrophoneIsMutedAndTheNameWaits() throws {
        let real = Real(), room = RoomMicrophone(real.device), ear = Ear()
        real.isMuted = true
        let one = try #require(listen(ear, to: room))
        #expect(room.waitOpen(one, for: .milliseconds(1), mayBeMuted: true) == .timedOut)
        real.opens()
        #expect(room.waitOpen(one, for: .seconds(5), mayBeMuted: true) == .opened)
        #expect(room.waitOpen(one, for: .seconds(5), mayBeMuted: false) == .failed(code: 11, hresult: 0))
        room.stop(one)
    }

    /// A quick press: the microphone is told to stop while somebody waits for it to open.
    @Test(.timeLimit(.minutes(1))) func aStopEndsTheWaitForTheOpening() async throws {
        let real = Real(), room = RoomMicrophone(real.device)
        let input = WindowsAudioInput(device: .room(room))
        let opening = Task { try await input.start(AudioInputConfiguration(voiceProcessing: false)) }
        while real.opened == 0 { await Task.yield() }
        await input.stop()
        await #expect(throws: WindowsMicrophoneError.self) { for try await _ in try await opening.value {} }
        #expect(real.closed == [1])
    }

    @Test("a sound never comes out before the one before it, whatever the server thinks of the device")
    func theLineOfTimeNeverGoesBack() {
        let ms: Int64 = 1_000_000, piece = 16 * ms
        var line = versailles_linux_audio_line(), now = 1_000_000 * ms, last: Int64 = 0, heardUntil: Int64 = 0
        /// `count` pieces from a device that holds each sound for `delay` ms, nil when the server does not say. `behind`: how many wait to be read.
        func hears(_ count: Int, delay: Int64?, behind: Int = 0) {
            for index in 0..<count {
                if index >= behind { now += piece }
                let waits = Int64(max(0, behind - index)) * piece
                versailles_linux_audio_line_goes_on(&line, now, piece, delay.map { now - piece - $0 * ms - waits } ?? 0)
                line.next += piece
                // The one before it heard this.
                guard line.next > heardUntil else { continue }
                #expect(line.next + line.delay > last)
                last = line.next + line.delay
            }
        }
        func another() { (heardUntil, line.has_begun, line.is_told) = (line.next, 0, 0) }
        // The server says it late, and changes its mind twice.
        hears(2, delay: nil)
        for delay in [150, 260, 30] as [Int64] {
            hears(5, delay: delay)
            #expect(line.delay == delay * ms && last == now, "the words are dated right at once")
        }
        // Unplugged: of the one in its place nothing is said at first.
        another()
        now += 100 * ms
        hears(1, delay: nil)
        for (delay, behind) in [(200, 0), (20, 14)] as [(Int64, Int)] {
            hears(300, delay: delay, behind: behind)
            #expect(abs(line.delay - delay * ms) < ms && abs(last - now) < ms)
            // A faster one, which was open for a while.
            another()
        }
    }

    @Test func eachMicrophoneIsKnownByAKeyThatSaysNothingOfIt() {
        // With no sound server there is none, and nothing is remembered.
        guard let microphone = MicrophoneInUse.current() else { return }
        #expect(microphone.key.count == 12 && microphone.key.allSatisfy(\.isHexDigit))
    }
}

@Suite struct WhyTheVoiceFailedTests {
    private func said(_ circumstances: MicrophoneCircumstances) -> String? {
        LinuxSpeech.whyItFailed(WindowsMicrophoneError.unavailable(circumstances), preferredLanguages: ["pt-BR"])
    }

    @Test func eachReasonIsSaidInPlainWords() {
        #expect(said(.init(lidClosed: nil, defaultInputIsBuiltIn: nil, muted: true)) == "O microfone está no mudo. Ative o microfone no sistema.")
        #expect(said(.init(lidClosed: nil, defaultInputIsBuiltIn: nil, noMicrophone: true))?.hasPrefix("Nenhum microfone encontrado.") == true)
        #expect(LinuxSpeech.whyItFailed(WindowsMicrophoneError.didNotRespond, preferredLanguages: ["pt-BR"]) == "O microfone não respondeu. Tente de novo.")
        #expect(LinuxSpeech.whyItFailed(VersaillesError.system(operation: "audio.input", code: 10), preferredLanguages: ["en"])
            == "No sound is coming from the microphone. Check the audio input.")
        // Not of the voice: the session says it in its own words.
        #expect(LinuxSpeech.whyItFailed(VersaillesError.system(operation: "input.click", code: 1)) == nil)
    }

    /// What is told of this system never sends the person to the settings of another.
    @Test func nothingSaidIsOfAnotherSystem() {
        for circumstances in [MicrophoneCircumstances.unread, .init(lidClosed: nil, defaultInputIsBuiltIn: nil, accessDenied: true)] {
            for language in ["pt-BR", "en"] {
                let said = LinuxSpeech.whyItFailed(WindowsMicrophoneError.unavailable(circumstances), preferredLanguages: [language])
                #expect(said?.contains("Windows") == false && said?.contains("Mac") == false && said?.isEmpty == false)
            }
        }
    }
}
