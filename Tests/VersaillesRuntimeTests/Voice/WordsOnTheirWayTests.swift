import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Who writes the words says so before anybody can read them (`WordsOnTheirWay`).
@Suite("Words on their way", .timeLimit(.minutes(5)))
struct WordsOnTheirWayTests {
    private static func said(_ text: String, isFinal: Bool = true) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test")
    }

    @Test func theyWaitUntilRead() async {
        let words = WordsOnTheirWay(), time = ManualTimeSource(), limit = time.source.now() + .seconds(2), no = Self.said("não"), before = words.now
        #expect(!words.hasWords(since: before))
        words.came(no)
        words.came(no)
        let other = words.came()
        #expect(words.hasWords(since: before) && !words.hasWords(since: words.now))
        let reading = Task { await words.areRead(since: before, by: limit, on: time.source) }
        #expect(await SignalWait.poll { words.waitersForTesting > 0 })
        words.isRead(no)
        #expect(words.waitersForTesting > 0)
        words.isRead(other)
        await reading.value
        #expect(!words.hasWords(since: before))
    }

    /// Each waits by itself, and what one gave up is no less on its way for the others.
    @Test func whoeverWaitsLooksAgainByItself() async {
        let words = WordsOnTheirWay(), time = ManualTimeSource(), start = time.source.now(), before = words.now
        words.came(Self.said("não"))
        let first = Task { await words.areRead(since: before, by: start + .seconds(2), on: time.source) }
        let second = Task { await words.areRead(since: before, by: start + .seconds(3), on: time.source) }
        #expect(await SignalWait.poll { words.waitersForTesting == 2 && time.sleeperCount == 2 })
        time.advance(by: .seconds(2))
        await first.value
        #expect(words.waitersForTesting == 1 && words.hasWords(since: before))
        words.lookAgain(since: before)
        await second.value
        #expect(words.hasWords(since: before))
        #expect(await SignalWait.poll { time.sleeperCount == 0 }, "nobody is left to be woken")
    }

    @Test("the microphone of a request says so before its words can be read")
    func theMicrophoneOfARequest() async throws {
        let words = WordsOnTheirWay(), format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(chunks: [AudioChunk(format: format, data: Data(count: 320), hostTimeNanos: 0)], staysOpen: true),
            speechToText: FakeSpeechToText(script: [Self.said("não", isFinal: false)]), onTheirWay: words))
        try await pipeline.start(locale: "pt-BR", format: format)
        try #require(await SignalWait.poll { words.hasWords(since: 0) })
        // It waits there for more sound. Closed, the microphone hands it over, and nobody noted it yet.
        await pipeline.stop()
        #expect(words.hasWords(since: 0))
        let hold = LoopLatch()
        let told = await pipeline.events.telling(words) { _ in await hold.enterAndWait() }
        let reading = Task {
            for await event in told {
                if case .transcript = event { return }
            }
        }
        try #require(await hold.waitUntilEntered())
        #expect(words.hasWords(since: 0), "told, and not noted yet")
        await hold.open()
        await reading.value
        #expect(!words.hasWords(since: 0))
    }

    @Test("the microphone of an answer holds a no from its first writing until who asked read it, and loses none by closing", arguments: [false, true])
    func theMicrophoneOfAnAnswer(closes: Bool) async throws {
        let words = WordsOnTheirWay(), recognizer = ScriptedOnDeviceRecognizer(), microphone = FakeAudioInput.openMicrophone()
        let listener = StopOnlyListener(audioInput: microphone, recognizer: recognizer, onTheirWay: words)
        await listener.expectAnswer(ExpectedAnswer(id: UUID(), aloud: nil))
        let commands = await listener.open(locale: "pt-BR", during: .question)
        let session = try #require(await recognizer.sessions.first)
        session.say("não")
        #expect(await SignalWait.poll { await listener.isWaitingForTesting })
        #expect(words.hasWords(since: 0), "it may not be the last word")
        if closes {
            await listener.close()
            #expect(words.hasWords(since: 0), "nobody knows what it was")
            return
        }
        session.say("não", isFinal: true)
        var given: ContinuousVoiceCommand?
        for await command in commands { given = command; break }
        guard case let .answer(answer)? = given else {
            Issue.record("\(String(describing: given))")
            return
        }
        #expect(answer.words == "não")
        #expect(words.hasWords(since: 0), "handed over, and not noted yet")
        words.isRead(answer.ticket)
        #expect(await SignalWait.poll { !words.hasWords(since: 0) })
        await listener.close()
    }
}
