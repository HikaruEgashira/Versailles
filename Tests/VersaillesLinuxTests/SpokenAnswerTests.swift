import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesLinux
@testable import VersaillesRuntime

/// What a question needs of the voice of this computer before a word answers it.
@Suite("An answer by voice on Linux", .timeLimit(.minutes(1)))
struct SpokenAnswerTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    /// Somebody who says it again and again, 0.7 s of a voice between silences, as fast as it is heard.
    private final class Room: AudioInput, @unchecked Sendable {
        private var tenth: UInt64 = 0
        let latency = Duration.zero, level = AsyncStream<Float> { $0.finish() }
        func start(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            AsyncThrowingStream { [self] in
                await Task.yield()
                guard !Task.isCancelled else { return nil }
                tenth += 1
                return AudioChunk(format: SpokenAnswerTests.format, data: Data(repeating: (3..<10).contains(tenth % 27) ? 0x20 : 0, count: 3_200),
                                  hostTimeNanos: tenth * 100_000_000)
            }
        }
        func stop() async {}
    }

    @Test("The microphone of an answer says which question was on the screen")
    func whichQuestion() async throws {
        let microphone = Room()
        let listener = StopOnlyListener(audioInput: microphone, recognizer: ParakeetSentences(hear: { $0.isEmpty ? ParakeetReading(text: "") : ParakeetReading(text: "confirmar") }),
                                        names: { WakePhraseDetector(phrases: ["Versailles"]) })
        let question = UUID()
        await listener.expectAnswer(ExpectedAnswer(id: question))
        for await command in await listener.open(locale: "pt-BR", during: .question) {
            guard case let .answer(answer) = command else { continue }
            #expect(answer.words == "confirmar" && answer.question == question)
            break
        }
        await listener.close()
    }

    @Test("The session has the clock of the words, which is the one of the microphone")
    func clock() throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(), configurationStore: bench.store)
        var dependencies = connected(assembly)
        #expect(dependencies.hostTime == nil)
        assembly.connectVoice(to: &dependencies)
        let before = WindowsAudioInput.hostTimeNanos(), told = try #require(dependencies.hostTime?())
        #expect((before...WindowsAudioInput.hostTimeNanos()).contains(told))
    }
}
