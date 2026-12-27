import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Reads what the test says, and keeps how loud each sound it was given is.
private actor LevelTranscriber: ParakeetTranscribing {
    private(set) var peaks: [Float] = []
    let confidence: Double?
    init(confidence: Double?) { self.confidence = confidence }

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        peaks.append(samples.map(abs).max() ?? 0)
        return ("abre as notas", confidence)
    }
}

@Suite("A voice too low for the model")
struct QuietVoiceTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)

    /// A second of the room, and one of a voice this loud (RMS).
    private static func sound(_ level: Float) -> [Float] {
        [Float](repeating: 0, count: 16_000) + (0..<16_000).map { level * Float(2).squareRoot() * sin(Float($0) * 2 * .pi * 220 / 16_000) }
    }

    private static func final(_ level: Float, raises: Bool, by reader: LevelTranscriber) async throws -> String? {
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "test", inference: reader, raisesAQuietVoice: raises)
        try await session.append(AudioChunk(format: format, data: sound(level).withUnsafeBytes { Data($0) }, hostTimeNanos: 0))
        try await session.finishInput()
        await session.cancel()
        var last: String?
        for try await transcript in session.transcripts where transcript.isFinal { last = transcript.text }
        return last
    }

    @Test(arguments: [Float(0.0005), 0.003, 0.02])
    func isReadAsLoudAsAnyOther(level: Float) async throws {
        let reader = LevelTranscriber(confidence: 0.9)
        #expect(try await Self.final(level, raises: true, by: reader) == "abre as notas")
        let peak = try #require(await reader.peaks.last)
        #expect(abs(peak - QuietVoice.ordinary * Float(2).squareRoot()) < 0.002)
    }

    @Test(arguments: [Float(0.04), 0.1, 0.3])
    func anOrdinaryVoiceGoesInAsItCame(level: Float) async throws {
        let reader = LevelTranscriber(confidence: 0.1)
        #expect(try await Self.final(level, raises: true, by: reader) == "abre as notas", "nor is it asked how sure the model is")
        #expect(abs(try #require(await reader.peaks.last) - level * Float(2).squareRoot()) < 0.002)
    }

    /// Raised, a cough or a fan may pass for a word: what the model doubts is nobody talking.
    @Test func whatTheModelDoubtsIsNoWord() async throws {
        #expect(try await Self.final(0.003, raises: true, by: LevelTranscriber(confidence: QuietVoice.surest - 0.05)) == "")
        #expect(try await Self.final(0.003, raises: true, by: LevelTranscriber(confidence: nil)) == "abre as notas")
    }

    /// Who waits for the name hears the room as it is: a television far away is not brought near.
    @Test func whoDidNotAskForItHearsTheSoundAsItCame() async throws {
        let reader = LevelTranscriber(confidence: 0.1)
        #expect(try await Self.final(0.003, raises: false, by: reader) == "abre as notas")
        #expect(try #require(await reader.peaks.last) < 0.005)
    }

    @Test func silenceIsNotRaised() {
        #expect(QuietVoice.raised([Float](repeating: 0, count: 16_000)) == nil)
        #expect(QuietVoice.raised([]) == nil)
    }
}
