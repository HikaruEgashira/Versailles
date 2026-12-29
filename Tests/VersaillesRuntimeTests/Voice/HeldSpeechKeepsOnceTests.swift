import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// What is said with the shortcut held is kept once: a piece that reaches back over what was kept already gives only its new part.
@Suite("Held speech keeps each part of what was said once")
struct HeldSpeechKeepsOnceTests {
    private static let ms: UInt64 = 1_000_000

    /// Sound that ends at `end` (in milliseconds of the test's clock) and lasts `milliseconds`, 16 samples to the millisecond.
    private static func heard(milliseconds: UInt64, endingAt end: UInt64) -> MicrophoneTail.Heard {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let data = Data(count: Int(milliseconds) * 16 * 2)
        return MicrophoneTail.Heard(chunk: AudioChunk(format: format, data: data, hostTimeNanos: end * ms), level: 0.5, microphone: .request)
    }

    @Test func aPieceReachingBackOverWhatWasKeptIsKeptOnlyOnce() {
        let held = HeldSpeech()
        held.begin { (from: 0, heard: []) }
        // What was said up to 100 ms is kept, and the shortcut comes up at 120 ms.
        held.hear([Self.heard(milliseconds: 100, endingAt: 100)])
        held.end(at: 120 * Self.ms)
        // The piece that comes next runs from 90 ms to 140 ms: its first 10 ms were kept already, and only 100 to 120 ms are new.
        held.hear([Self.heard(milliseconds: 50, endingAt: 140)])
        held.isNext(true)
        let taken = held.take()
        let samples = (taken?.chunks ?? []).reduce(0) { $0 + $1.data.count / 2 }
        #expect(samples == 120 * 16, "120 ms, each part of what was said once: 90 to 100 ms is not there twice")
    }
}
