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
                sound.take($0, reference: (played, played), volume: 1, loudspeaker: 1, comesOut: true, elsewhere: index < end, endedAt: moment(index)).samples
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

    /// Two seconds of each: nothing, music, a loudspeaker that is sent nothing, another output, music that did not come to be compared,
    /// and music silenced by the volume, which is still listened to.
    @Test func whetherSomethingCameOutIsKnownOfEachMoment() {
        let sound = PlayedSound(), silence = [Int16](repeating: 0, count: block)
        let music = (0..<block).map { FakeMusicMac.music($0) }, zeros = [Float](repeating: 0, count: block)
        func out(_ blocks: Range<Int>, _ played: [Float]?, loudspeaker: Int = 1, comesOut: Bool = true, elsewhere: Bool = false) {
            for index in blocks {
                _ = silence.withUnsafeBufferPointer {
                    sound.take($0, reference: played.map { ($0, $0) }, volume: 1, loudspeaker: loudspeaker, comesOut: comesOut, elsewhere: elsewhere,
                               endedAt: moment(index))
                }
            }
        }
        func came(_ blocks: ClosedRange<Int>) -> Bool? { sound.cameOut(from: moment(blocks.lowerBound), to: moment(blocks.upperBound)) }
        out(0..<125, nil, loudspeaker: 0, comesOut: false)
        out(125..<250, music)
        out(250..<375, zeros)
        out(375..<500, zeros, elsewhere: true)
        out(500..<625, nil, loudspeaker: 0)
        out(625..<750, music, comesOut: false)
        #expect(came(10...120) == false)
        #expect(came(10...130) == true && came(240...300) == true, "a part of it is enough")
        #expect(came(255...260) == true, "it is still in the room")
        #expect(came(290...370) == false)
        #expect(came(380...490) == true)
        #expect(came(540...620) == nil && came(600...700) == nil, "nobody knows what it is")
        #expect(came(630...740) == false)
        // Not of a time when nobody listened: before the microphone, after it, and in the middle.
        #expect(came(-100...50) == nil && came(700...900) == nil && came(800...850) == nil)
        out(900..<1_000, nil, loudspeaker: 0, comesOut: false)
        #expect(came(700...950) == nil && came(910...990) == false)
        // One block that did not come is no word; half a second is.
        out(1_001..<1_100, zeros)
        out(1_100..<1_130, nil)
        out(1_130..<1_200, zeros)
        #expect(came(950...1_090) == false && came(1_050...1_180) == nil)
        out(1_200..<6_000, nil, loudspeaker: 0, comesOut: false)
        #expect(came(130...240) == nil && came(5_000...5_900) == false, "only the last minute is kept")
    }

    @Test func withNothingPlayingTheMicrophoneIsLeftAsItIs() {
        let sound = PlayedSound()
        let samples = (0..<block).map { Int16($0) }
        func out(_ loudspeaker: Int, _ index: Int) -> (samples: [Float], endedAt: UInt64) {
            samples.withUnsafeBufferPointer { sound.take($0, reference: nil, volume: 1, loudspeaker: loudspeaker, comesOut: loudspeaker != 0, endedAt: moment(index)) }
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
            silence.withUnsafeBufferPointer { sound.take($0, reference: nil, volume: 1, loudspeaker: 1, comesOut: true, endedAt: moment(index)) }
        }.filter { !$0.samples.isEmpty }
        #expect(out.allSatisfy { $0.samples.count == block })
        #expect(out.map(\.endedAt) == (0..<20 - CleanSpeech.ahead).map(moment))
        let last = sound.finish()
        #expect(last.samples.count == CleanSpeech.ahead * block && last.endedAt == moment(19))
        #expect(sound.finish().samples.isEmpty)
    }
}
