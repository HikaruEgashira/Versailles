import Foundation
import Testing
import VersaillesCore
@testable import VersaillesLinux

@Suite struct PlayedSoundTests {
    private let block = PlayedSound.block

    /// A loudspeaker 40 ms away for some seconds, with somebody from `start` on:
    /// what comes out, block by block, and who said the words of the last second when `read` writes down what played.
    private func heard(blocks: Int, saidFrom start: Int, elsewhereUntil end: Int = 0, read: ParakeetHearing? = nil) async -> (out: [Float], who: MeasuredVoice?) {
        let sound = PlayedSound()
        var out: [Float] = []
        for index in 0..<blocks {
            let samples = index * block..<(index + 1) * block
            let played = samples.map { FakeMusicMac.music($0) }
            let voice = samples.map { index < start ? 0 : 0.3 * FakeMusicMac.music($0 + 9_000_000) * abs(sin(Float($0) / 2_000)) }
            let microphone = zip(samples, voice).map { Int16((0.3 * FakeMusicMac.music($0 - 640) + $1) * 32_767) }
            out += microphone.withUnsafeBufferPointer {
                sound.take($0, reference: (played, played), volume: 1, loudspeaker: 1, elsewhere: index < end, endedAt: moment(index)).samples
            }
        }
        let first = min(start, blocks - 62) + 4
        return (out, await sound.whoSaid("abre agenda", at: [moment(first), moment(first + 20), moment(first + 40)], read: read))
    }

    private func moment(_ index: Int) -> UInt64 { UInt64(index + 1_000) * 16_000_000 }

    private func level(_ out: [Float], _ blocks: Range<Int>) -> Float { CleanSpeech.rms(Array(out[blocks.lowerBound * block..<blocks.upperBound * block])) }

    @Test func aVoiceOverWhatPlaysStaysAndIsOfSomebodyThere() async {
        let (out, who) = await heard(blocks: 380, saidFrom: 300)
        #expect(level(out, 200..<290) < 0.008)
        #expect(level(out, 310..<370) > 0.02)
        #expect(who == .room)
    }

    /// What comes out through another output is in nothing that is compared: nobody can tell who spoke.
    @Test func whatPlaysThroughAnotherOutputIsNobodyThere() async {
        #expect(await heard(blocks: 380, saidFrom: 300, elsewhereUntil: 380).who == nil)
        // It ended right before the first word, which may be its echo; and long before it.
        #expect(await heard(blocks: 380, saidFrom: 300, elsewhereUntil: 290).who == nil)
        #expect(await heard(blocks: 380, saidFrom: 300, elsewhereUntil: 200).who == .room)
    }

    /// With nobody there, the sound proves nothing, and the words tell: what played had these very ones, some of them, or could not
    /// be read.
    @Test(arguments: [("abre agenda", .loudspeaker), ("abre janela", .mixed), (nil, nil)] as [(String?, MeasuredVoice?)])
    func whatTheSoundDoesNotProveTheWordsMay(played: String?, who: MeasuredVoice?) async {
        let read: ParakeetHearing = { _ in
            guard let played else { throw VersaillesError.providerUnavailable("test") }
            // When the ones of the microphone were: what is read starts 0.9 s before them.
            return ParakeetReading(text: played, wordMarks: [14_400, 14_400 + 20 * PlayedSound.block, 14_400 + 40 * PlayedSound.block])
        }
        #expect(await heard(blocks: 380, saidFrom: 380, read: read).who == who)
    }

    @Test func withNothingPlayingTheMicrophoneIsLeftAsItIs() {
        let sound = PlayedSound()
        let samples = (0..<block).map { Int16($0) }
        func out(_ loudspeaker: Int, _ index: Int) -> (samples: [Float], endedAt: UInt64) {
            samples.withUnsafeBufferPointer { sound.take($0, reference: nil, volume: 1, loudspeaker: loudspeaker, endedAt: moment(index)) }
        }
        let same = samples.map { Float($0) / 32_768 }
        #expect(out(0, 0) == (same, moment(0)))
        // What waited while something played comes first, and nothing is lost.
        #expect((1...3).flatMap { out(1, $0).samples }.isEmpty)
        #expect(out(0, 4) == (same + same + same + same, moment(4)))
    }

    /// While something plays it comes out some blocks later, with the moment it was heard and not the one it came out.
    @Test func whatWaitsKeepsTheMomentItWasHeard() {
        let sound = PlayedSound(), silence = [Int16](repeating: 0, count: block)
        let out = (0..<20).map { index in
            silence.withUnsafeBufferPointer { sound.take($0, reference: nil, volume: 1, loudspeaker: 1, endedAt: moment(index)) }
        }.filter { !$0.samples.isEmpty }
        #expect(out.allSatisfy { $0.samples.count == block })
        #expect(out.map(\.endedAt) == (0..<20 - CleanSpeech.ahead).map(moment))
        let last = sound.finish()
        #expect(last.samples.count == CleanSpeech.ahead * block && last.endedAt == moment(19))
        #expect(sound.finish().samples.isEmpty)
    }
}
