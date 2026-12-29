import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestServer
import VersaillesTestSupport

/// The voice in the cloud when the network goes away with the microphone open. The network is made up: nothing here
/// touches the one of this computer.
@Suite struct OfflineVoiceTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    private static func chunk(_ byte: UInt8) -> AudioChunk {
        AudioChunk(format: format, data: Data(repeating: byte, count: 640), hostTimeNanos: UInt64(byte))
    }

    /// The network, and a cloud voice that answers only while it is there.
    private final class Cloud: HTTPTransport, @unchecked Sendable {
        enum Way {
            case answers
            /// Never, until given up on: as URLSession, it then throws.
            case hangs
            /// Once the test says so, given up on or not.
            case holds
        }

        private let lock = NSLock()
        private var up = true, failing = false, cutting = false, reached = false, how = Way.answers
        private var sent = 0, streamed = 0, abandoned = 0
        private var opening = false
        private var held: [CheckedContinuation<Void, Never>] = []
        private var heldReplies: [AsyncThrowingStream<Data, Error>.Continuation] = []
        /// A request got there: once for the test, once for whoever counts its time.
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        let (deadline, due) = AsyncStream<Void>.makeStream()
        /// It was asked whether it is there, and has answered.
        let (questions, asked) = AsyncStream<Void>.makeStream()

        private func arrive() {
            arrived.yield()
            due.yield()
        }

        var isUp: Bool { get { lock.withLock { up } } set { lock.withLock { up = newValue } } }
        /// The computer says it has a network, and nothing gets through.
        var leadsNowhere: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
        /// A reply stops half way.
        var cutsReplies: Bool { get { lock.withLock { cutting } } set { lock.withLock { cutting = newValue } } }
        /// What it says to being asked whether it is there.
        var saysItIsThere: Bool { get { lock.withLock { reached } } set { lock.withLock { reached = newValue } } }
        var way: Way { get { lock.withLock { how } } set { lock.withLock { how = newValue } } }
        var requests: Int { lock.withLock { sent } }
        var replies: Int { lock.withLock { streamed } }
        /// Replies let go of before they ended.
        var repliesGivenUp: Int { lock.withLock { abandoned } }
        /// A reply that does not end at once still sends its first sound; the test then says when its time ran out.
        var opensReplies: Bool { get { lock.withLock { opening } } set { lock.withLock { opening = newValue } } }

        func release() {
            let (waiting, replies) = lock.withLock {
                defer { held = []; heldReplies = [] }
                return (held, heldReplies)
            }
            waiting.forEach { $0.resume() }
            for reply in replies {
                reply.yield(Data([1, 0]))
                reply.finish()
            }
        }

        func answers(_ url: URL) async -> Bool {
            let answer = saysItIsThere
            asked.yield()
            return answer
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let way = lock.withLock { sent += 1; return how }
            switch way {
            case .answers: arrive()
            case .hangs:
                arrive()
                do { try await Task.sleep(for: .seconds(600)) } catch { throw URLError(.cancelled) }
            case .holds:
                await withCheckedContinuation { waiting in
                    lock.withLock { held.append(waiting) }
                    arrive()
                }
            }
            guard isUp, !leadsNowhere else { throw VersaillesError.network("offline") }
            return HTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"text":"from the cloud"}"#.utf8))
        }

        func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
            let way = lock.withLock { streamed += 1; return how }
            return AsyncThrowingStream { continuation in
                if way != .answers {
                    continuation.onTermination = { end in
                        if case .cancelled = end { self.lock.withLock { self.abandoned += 1 } }
                    }
                    if way == .holds { self.lock.withLock { self.heldReplies.append(continuation) } }
                    guard self.opensReplies else { return self.arrive() }
                    continuation.yield(Data([1, 0]))
                    return
                }
                guard self.isUp, !self.leadsNowhere else { return continuation.finish(throwing: VersaillesError.network("offline")) }
                continuation.yield(Data([1, 0]))
                continuation.finish(throwing: self.cutsReplies ? VersaillesError.network("cut") : nil)
            }
        }
    }

    /// The recognizer of this computer: says how much sound it was given.
    private final class Here: SpeechToTextProvider, SpeechPrewarming, @unchecked Sendable {
        let id = ProviderID(rawValue: "here")
        let kind = ProviderKind.speechToText
        let displayName = "Here"
        let capabilities: Set<Capability> = [.speechToText]
        private let lock = NSLock()
        private var opened: [String] = [], appended: [Int] = [], prepared = 0
        let fails: Bool

        init(fails: Bool = false) { self.fails = fails }

        /// The language of each session, and how many pieces each got.
        var locales: [String] { lock.withLock { opened } }
        var pieces: [Int] { lock.withLock { appended } }
        var preparations: Int { lock.withLock { prepared } }

        func supportedLocales() async -> [String] { ["pt-BR"] }
        func prepareForListening(locale: String) async { lock.withLock { prepared += 1 } }
        func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
            lock.withLock { opened.append(locale) }
            return Session(self)
        }

        private final class Session: SpeechToTextSession, @unchecked Sendable {
            let (transcripts, out) = AsyncThrowingStream<Transcript, Error>.makeStream()
            private let owner: Here
            private var bytes = 0, count = 0
            init(_ owner: Here) { self.owner = owner }
            func append(_ chunk: AudioChunk) async throws { owner.lock.withLock { bytes += chunk.data.count; count += 1 } }
            func finishInput() async throws {
                let heard = owner.lock.withLock { owner.appended.append(count); return bytes }
                if owner.fails { throw VersaillesError.providerUnavailable("here") }
                out.yield(Transcript(id: UUID(), text: "here \(heard)", isFinal: true, locale: "pt-BR", confidence: nil,
                                     startedAt: .distantPast, updatedAt: Date(), providerID: "here"))
            }
            func cancel() async { out.finish() }
        }
    }

    private struct Voice {
        let cloud = Cloud()
        let clock = ManualWakeClock()
        let here: Here?
        let network: NetworkLoss
        let provider: OfflineSpeechToText
        private let wait: @Sendable () async throws -> Void

        /// `patienceRunsOut`: the time the cloud has goes by as soon as it has the request. Otherwise it never does.
        init(here: Here? = Here(), patienceRunsOut: Bool = false) {
            let cloud = cloud
            self.here = here
            network = NetworkLoss(isUp: { cloud.isUp }, clock: clock)
            let wait: @Sendable () async throws -> Void = {
                if patienceRunsOut { for await _ in cloud.deadline { break } }
                else { try await Task.sleep(for: .seconds(3_600)) }
            }
            self.wait = wait
            provider = OfflineSpeechToText(
                OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(), transport: cloud),
                here: { here }, network: network, wait: wait)
        }

        func speaker(here: FakeTextToSpeech) -> OfflineTextToSpeech {
            OfflineTextToSpeech(
                OpenAISpeechTextToSpeechProvider(configuration: OpenAISpeechConfiguration(), transport: cloud),
                here: here, network: network, wait: wait)
        }
    }

    /// One open session, and what it wrote of each sentence.
    private struct Listening {
        let session: any SpeechToTextSession
        var words: AsyncThrowingStream<Transcript, Error>.AsyncIterator

        init(_ provider: OfflineSpeechToText, locale: String = "pt-BR") async throws {
            session = try await provider.makeSession(locale: locale, format: OfflineVoiceTests.format)
            words = session.transcripts.makeAsyncIterator()
        }

        mutating func say(_ chunks: Int = 2) async throws -> String? {
            for byte in 0..<chunks { try await session.append(OfflineVoiceTests.chunk(UInt8(byte + 1))) }
            try await session.finishInput()
            return try await words.next()?.text
        }
    }

    /// A sentence on its way to the cloud.
    private static func saying(_ session: any SpeechToTextSession, to cloud: Cloud) async throws -> Task<Void, Error> {
        try await session.append(chunk(1))
        let reading = Task { try await session.finishInput() }
        for await _ in cloud.arrivals { break }
        return reading
    }

    @Test func theSentenceAfterTheNetworkDropsIsReadHereAndTheCloudIsNotAsked() async throws {
        let voice = Voice()
        var listening = try await Listening(voice.provider)
        #expect(try await listening.say() == "from the cloud")
        voice.cloud.isUp = false
        #expect(try await listening.say() == "here 1280")
        #expect(voice.cloud.requests == 1)
    }

    /// The whole way, the network dropping and coming back between and inside sentences: each is written once.
    @Test(.timeLimit(.minutes(5))) func everySentenceIsWrittenOnceWithTheMicrophoneOpen() async throws {
        let voice = Voice()
        let audio = FakeAudioInput(staysOpen: true)
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: audio, speechToText: voice.provider, voiceInput: { VoiceInputSettings() }),
            // The words are waited for, however busy the machine: the end of a sentence never passes them.
            configuration: VoiceEndpointingConfiguration(finalDrainTimeout: .seconds(300)))
        try await pipeline.start(locale: "pt-BR", format: Self.format)
        var events = await pipeline.events.makeAsyncIterator()
        var time: UInt64 = 0
        func sound(_ range: Range<Int>) {
            for index in range {
                time += 10_000_000
                let sample: [UInt8] = index < 30 ? [0xE0, 0x2E] : [0, 0]
                audio.deliver(AudioChunk(format: Self.format, data: Data((0..<160).flatMap { _ in sample }), hostTimeNanos: time))
            }
        }
        var sentences: [[String]] = []
        for drops in [false, true, true, false] {
            sound(0..<20)
            voice.cloud.isUp = !drops
            sound(20..<100)
            var words: [String] = []
            while let event = await events.next() {
                if case let .transcript(transcript) = event, transcript.isFinal { words.append(transcript.text) }
                if case .endpointReached = event { break }
            }
            sentences.append(words)
        }
        #expect(sentences.allSatisfy { $0.count == 1 })
        #expect(sentences.first == ["from the cloud"])
        #expect(sentences.dropFirst().allSatisfy { $0.first?.hasPrefix("here ") == true })
        #expect(await pipeline.isListeningNow)
        await pipeline.stop()
    }

    @Test func theSentenceBeingSaidAsTheNetworkDropsIsReadFromWhatWasRecorded() async throws {
        let voice = Voice()
        var listening = try await Listening(voice.provider)
        try await listening.session.append(Self.chunk(1))
        voice.cloud.isUp = false
        #expect(try await listening.say(1) == "here 1280")
    }

    /// In pieces a recognizer that takes sound as it is said loses some, and what it makes of the rest may answer a question.
    @Test func theSoundIsReadHereInOnePieceAndInTheLanguageOfTheSession() async throws {
        let voice = Voice()
        voice.cloud.isUp = false
        var listening = try await Listening(voice.provider, locale: "en-US")
        #expect(try await listening.say(5) == "here 3200")
        #expect(voice.here?.pieces == [1])
        #expect(voice.here?.locales == ["en-US"])
    }

    @Test func aCloudThatCannotBeReachedGivesTheSentenceToThisComputer() async throws {
        let voice = Voice()
        voice.cloud.leadsNowhere = true
        var listening = try await Listening(voice.provider)
        #expect(try await listening.say() == "here 1280")
        #expect(voice.cloud.requests == 1)
    }

    @Test func theCloudHearsAgainOnceTheNetworkStaysBack() async throws {
        let voice = Voice()
        var listening = try await Listening(voice.provider)
        voice.cloud.isUp = false
        #expect(try await listening.say() == "here 1280")
        voice.cloud.isUp = true
        voice.clock.advance(by: NetworkLoss.hold)
        #expect(try await listening.say() == "from the cloud")
    }

    @Test func aNetworkThatComesAndGoesDoesNotChangeTheVoiceAtEverySentence() async throws {
        let voice = Voice()
        var listening = try await Listening(voice.provider)
        for up in [false, true, false, true] {
            voice.cloud.isUp = up
            #expect(try await listening.say() == "here 1280")
            voice.clock.advance(by: .seconds(1))
        }
        #expect(voice.cloud.requests == 0)
    }

    @Test func givingUpOnASentenceIsNotALostNetwork() async throws {
        let voice = Voice()
        voice.cloud.way = .hangs
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        reading.cancel()
        _ = await reading.result
        #expect(await !voice.network.isGone())
        voice.cloud.way = .answers
        #expect(try await listening.say() == "from the cloud")
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        for try await _ in voice.speaker(here: system).synthesize("Pronto.", voice: nil, locale: "pt-BR") {}
        #expect(system.recordedRequests().isEmpty)
    }

    // A cloud that never gave way would hold this for ever.
    @Test(.timeLimit(.minutes(5)))
    func aCloudWithNoSignOfLifeGivesWayAndItsLateAnswerIsThrownAway() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        var listening = try await Listening(voice.provider)
        #expect(try await listening.say() == "here 1280")
        voice.cloud.release()
        // The next one is read here too, and nothing of the first is in front of it.
        #expect(try await listening.say(3) == "here 1920")
        #expect(voice.cloud.requests == 1)
        #expect(OfflineSpeechToText.patience < InvocationConfiguration.speechLimit)
    }

    /// Slow is not gone: a service that says it is there is waited for, as long as it was before.
    @Test func aCloudThatSaysItIsThereIsWaitedFor() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.saysItIsThere = true
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        // Room for the time it has to go by.
        for _ in 0..<1_000 { await Task.yield() }
        voice.cloud.release()
        try await reading.value
        #expect(try await listening.words.next()?.text == "from the cloud")
        #expect(voice.here?.pieces == [])
    }

    // A question asked only once would leave the sentence with a cloud that went quiet after answering it.
    @Test(.timeLimit(.minutes(5)))
    func aCloudThatGoesQuietAfterAnsweringGivesWay() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.saysItIsThere = true
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        var questions = voice.cloud.questions.makeAsyncIterator()
        // The first time it was there, so it is asked again.
        _ = await questions.next()
        _ = await questions.next()
        voice.cloud.saysItIsThere = false
        voice.cloud.due.yield()
        _ = await questions.next()
        voice.cloud.due.yield()
        try await reading.value
        #expect(try await listening.words.next()?.text == "here 640")
    }

    /// The app reads this time to know whether the words came before a cut: it is when they began to be said, not when
    /// they were read.
    @Test func theWordsAreDatedFromTheFirstSoundOfTheSentence() async throws {
        let voice = Voice()
        voice.cloud.isUp = false
        var listening = try await Listening(voice.provider)
        let before = Date()
        try await listening.session.append(Self.chunk(1))
        let appended = Date()
        try await listening.session.finishInput()
        let next = try await listening.words.next()
        let said = try #require(next)
        #expect(said.startedAt >= before && said.startedAt <= appended)
    }

    @Test func withNobodyHereTheCloudKeepsAllTheTimeItHad() async throws {
        // Superseded by ``withNobodyHereACloudThatSaysItIsThereIsStillWaitedFor``: a cloud that
        // says it is there keeps all the time it had; one that shows no sign of life for
        // `patience` ends saying nobody hears (``withNobodyHereACloudWithNoSignOfLifeEndsSayingSo``).
        let voice = Voice(here: nil, patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.saysItIsThere = true
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        for _ in 0..<1_000 { await Task.yield() }
        voice.cloud.release()
        try await reading.value
        #expect(try await listening.words.next()?.text == "from the cloud")
    }

    @Test func nothingIsWrittenOfASentenceOnceTheSessionClosed() async throws {
        let voice = Voice()
        voice.cloud.way = .holds
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        await listening.session.cancel()
        voice.cloud.release()
        _ = await reading.result
        #expect(try await listening.words.next() == nil)
    }

    @Test func aFailureHereWithTheNetworkBackStillAsksTheCloud() async throws {
        let voice = Voice(here: Here(fails: true))
        await voice.network.failed()
        var listening = try await Listening(voice.provider)
        #expect(try await listening.say() == "from the cloud")
        #expect(voice.cloud.requests == 1)
    }

    @Test func aFailureHereWithNoCloudEitherIsTheOneTold() async throws {
        let voice = Voice(here: Here(fails: true))
        voice.cloud.isUp = false
        var listening = try await Listening(voice.provider)
        await #expect(throws: VersaillesError.providerUnavailable("here")) { _ = try await listening.say() }
    }

    @Test func theVoiceHereGetsReadyAheadOnlyWithTheNetworkGone() async throws {
        let voice = Voice()
        await voice.provider.prepareForListening(locale: "pt-BR")
        #expect(voice.here?.preparations == 0)
        voice.cloud.isUp = false
        await voice.provider.prepareForListening(locale: "pt-BR")
        #expect(voice.here?.preparations == 1)
    }

    @Test func withNobodyHereTheListeningEndsSayingWhatToDo() async throws {
        let voice = Voice(here: nil)
        var listening = try await Listening(voice.provider)
        voice.cloud.isUp = false
        await #expect(throws: OfflineSpeechToText.nobodyHears) { _ = try await listening.say() }
        #expect(OfflineSpeechToText.warning(for: OfflineSpeechToText.nobodyHears)?.isEmpty == false)
    }

    /// A server on this network needs no internet: with nobody here, it is still asked.
    @Test func withNobodyHereACloudThatStillAnswersIsHeard() async throws {
        let cloud = Cloud()
        let provider = OfflineSpeechToText(
            OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(), transport: cloud),
            here: { nil }, network: NetworkLoss(isUp: { false }))
        var listening = try await Listening(provider)
        #expect(try await listening.say() == "from the cloud")
    }

    @Test(arguments: [true, false])
    func theReplyIsReadHereWhenTheCloudIsOutOfReach(_ seenGone: Bool) async throws {
        let voice = Voice()
        if seenGone { voice.cloud.isUp = false } else { voice.cloud.leadsNowhere = true }
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        var heard: [AudioChunk] = []
        for try await chunk in voice.speaker(here: system).synthesize("Pronto.", voice: "nova", locale: "pt-BR") { heard.append(chunk) }
        #expect(heard == [Self.chunk(9)])
        #expect(system.recordedRequests() == [.init(text: "Pronto.", voice: nil, locale: "pt-BR")])
        // Knowing it is gone, the cloud is not asked.
        #expect(voice.cloud.replies == (seenGone ? 0 : 1))
    }

    @Test func aReplyCutHalfWayIsNotReadAgainFromTheStart() async throws {
        let voice = Voice()
        voice.cloud.cutsReplies = true
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        var heard: [Data] = []
        await #expect(throws: VersaillesError.network("cut")) {
            for try await chunk in voice.speaker(here: system).synthesize("Pronto.", voice: nil, locale: "pt-BR") {
                heard.append(chunk.data)
            }
        }
        #expect(heard == [Data([1, 0])])
        #expect(system.recordedRequests().isEmpty)
    }

    // A cloud that never gave way would hold this for ever.
    @Test(.timeLimit(.minutes(5)))
    func aReplyWithNoSignOfTheCloudIsReadHere() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        var heard: [AudioChunk] = []
        for try await chunk in voice.speaker(here: system).synthesize("Pronto.", voice: nil, locale: "pt-BR") { heard.append(chunk) }
        #expect(heard == [Self.chunk(9)])
        #expect(await voice.network.isGone())
        // What the cloud was asked for is let go of: its sound would come on top of the one heard.
        _ = await SignalWait.poll { voice.cloud.repliesGivenUp > 0 }
        #expect(voice.cloud.repliesGivenUp == 1)
    }

    private static func reading(_ speaker: OfflineTextToSpeech) -> Task<[Data], Error> {
        Task {
            var heard: [Data] = []
            for try await chunk in speaker.synthesize("Pronto.", voice: nil, locale: "pt-BR") { heard.append(chunk.data) }
            return heard
        }
    }

    @Test func aReplyFromACloudThatSaysItIsThereIsWaitedFor() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.saysItIsThere = true
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        let reading = Self.reading(voice.speaker(here: system))
        for await _ in voice.cloud.arrivals { break }
        // Room for the time it has to go by.
        for _ in 0..<1_000 { await Task.yield() }
        voice.cloud.release()
        #expect(try await reading.value == [Data([1, 0])])
        #expect(system.recordedRequests().isEmpty)
    }

    @Test func aReplyThatBeganInTheCloudDoesNotChangeVoice() async throws {
        // Superseded by ``aReplyThatBeginsAndThenGoesQuietEndsThereAndIsNotReadAgain``: once the
        // reply began, silence for `patience` ends the speech there; it is never read again from
        // the start in another voice, and the pill is not left on "speaking".
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.opensReplies = true
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        var heard: [Data] = []
        for try await chunk in voice.speaker(here: system).synthesize("Pronto.", voice: nil, locale: "pt-BR") {
            heard.append(chunk.data)
            guard heard.count == 1 else { continue }
            voice.cloud.due.yield()
            for _ in 0..<1_000 { await Task.yield() }
        }
        #expect(heard == [Data([1, 0])])
        #expect(system.recordedRequests().isEmpty)
    }

    @Test func aReplyGivenUpOnWhileItIsAwaitedIsNotReadHere() async throws {
        let voice = Voice()
        voice.cloud.way = .hangs
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        let reading = Self.reading(voice.speaker(here: system))
        for await _ in voice.cloud.arrivals { break }
        reading.cancel()
        _ = await reading.result
        for _ in 0..<1_000 { await Task.yield() }
        #expect(system.recordedRequests().isEmpty)
        #expect(await !voice.network.isGone())
    }

    /// The real transport, with a server on this computer that never answers.
    @Test(.timeLimit(.minutes(1))) func givingUpOnARealUploadIsNotALostNetwork() async throws {
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        let server = try VersaillesTestServer.LocalHTTPServer(signal: { arrived.yield() })
        defer { server.stop() }
        let network = NetworkLoss()
        let provider = OfflineSpeechToText(
            OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(baseURL: server.url("/silent")),
                                       transport: URLSessionTransport(keepAlive: nil)),
            here: { Here() }, network: network, wait: { try await Task.sleep(for: .seconds(3_600)) })
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(Self.chunk(1))
        let reading = Task { try await session.finishInput() }
        for await _ in arrivals { break }
        reading.cancel()
        await session.cancel()
        _ = await reading.result
        #expect(await !network.isGone())
    }


    /// Nothing here and the cloud shows no sign of life for `patience`: the listening ends
    /// saying there is nobody to hear, instead of waiting out the cloud.
    @Test(.timeLimit(.minutes(5)))
    func withNobodyHereACloudWithNoSignOfLifeEndsSayingSo() async throws {
        let voice = Voice(here: nil, patienceRunsOut: true)
        voice.cloud.way = .holds
        var listening = try await Listening(voice.provider)
        await #expect(throws: OfflineSpeechToText.nobodyHears) { _ = try await listening.say() }
        #expect(OfflineSpeechToText.warning(for: OfflineSpeechToText.nobodyHears)?.isEmpty == false)
        #expect(voice.cloud.requests == 1)
        #expect(OfflineSpeechToText.nobodyHears(preferredLanguages: ["pt-BR"]) == .unsupported(
            "Não consegui falar com a voz na nuvem, e não há voz neste computador. Confira a internet ou escolha outra voz."))
        #expect(OfflineSpeechToText.nobodyHears(preferredLanguages: ["en-US"]) == .unsupported(
            "I couldn't reach the cloud voice, and there's no voice on this computer. Check your connection or pick another voice."))
    }

    /// Nothing here but the cloud says it is there: it is still waited for, as long as before.
    @Test func withNobodyHereACloudThatSaysItIsThereIsStillWaitedFor() async throws {
        let voice = Voice(here: nil, patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.saysItIsThere = true
        var listening = try await Listening(voice.provider)
        let reading = try await Self.saying(listening.session, to: voice.cloud)
        for _ in 0..<1_000 { await Task.yield() }
        voice.cloud.release()
        try await reading.value
        #expect(try await listening.words.next()?.text == "from the cloud")
    }

    /// A reply that began and then the cloud goes quiet for `patience`: the speech ends
    /// there, at the moment the patience ran out, and the reply is never read again from
    /// the start. The pill is not left on "speaking".
    @Test(.timeLimit(.minutes(5)))
    func aReplyThatBeginsAndThenGoesQuietEndsThereAndIsNotReadAgain() async throws {
        let voice = Voice(patienceRunsOut: true)
        voice.cloud.way = .holds
        voice.cloud.opensReplies = true
        let system = FakeTextToSpeech(chunks: [Self.chunk(9)])
        var heard: [Data] = []
        for try await chunk in voice.speaker(here: system).synthesize("Pronto.", voice: nil, locale: "pt-BR") {
            heard.append(chunk.data)
            guard heard.count == 1 else { continue }
            // Patience runs out with the cloud saying nothing (it is not reached).
            voice.cloud.due.yield()
            for _ in 0..<1_000 { await Task.yield() }
        }
        #expect(heard == [Data([1, 0])])
        #expect(system.recordedRequests().isEmpty)
        // The cloud request was let go: its late sound would come on top of nothing.
        _ = await SignalWait.poll { voice.cloud.repliesGivenUp > 0 }
        #expect(voice.cloud.repliesGivenUp == 1)
    }

    /// A cloud that says it is there and nothing else until told to, behind a client that gives up after the request's own limit of quiet.
    /// Time goes by only when the test says so.
    private final class SlowCloud: HTTPTransport, @unchecked Sendable {
        let (arrivals, arrived) = AsyncStream<Void>.makeStream()
        private let lock = NSLock()
        private var waiting: CheckedContinuation<HTTPResponse, any Error>?
        private var left: Duration = .zero

        func answers(_ url: URL) async -> Bool { true }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { waiting = continuation; left = request.timeout ?? .zero }
                    if Task.isCancelled { end(.failure(URLError(.cancelled))) }
                    arrived.yield()
                }
            } onCancel: { end(.failure(URLError(.cancelled))) }
        }

        func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }

        func pass(_ time: Duration) {
            if lock.withLock({ left -= time; return left <= .zero }) { end(.failure(URLError(.timedOut))) }
        }

        func answer() {
            end(.success(HTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"text":"from the cloud"}"#.utf8))))
        }

        private func end(_ result: Result<HTTPResponse, any Error>) {
            lock.withLock { let held = waiting; waiting = nil; return held }?.resume(with: result)
        }
    }

    /// `seconds` of sound, said to a cloud that has it and is silent, with no voice here to take over.
    private static func dictating(_ seconds: Int) async throws -> (cloud: SlowCloud, listening: Listening, reading: Task<Void, Error>) {
        let cloud = SlowCloud()
        let provider = OfflineSpeechToText(
            OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(), transport: cloud),
            here: { nil }, network: NetworkLoss(clock: ManualWakeClock()),
            wait: { try await Task.sleep(for: .seconds(3_600)) })
        let listening = try await Listening(provider)
        for _ in 0..<seconds {
            try await listening.session.append(AudioChunk(format: format, data: Data(count: 32_000), hostTimeNanos: 0))
        }
        let session = listening.session
        let reading = Task { try await session.finishInput() }
        for await _ in cloud.arrivals { break }
        return (cloud, listening, reading)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(3, 63), (60, 120), (300, 360)])
    func anAnswerJustInsideTheTimeOfTheSoundCounts(seconds: Int, waited: Int) async throws {
        var (cloud, listening, reading) = try await Self.dictating(seconds)
        cloud.pass(.seconds(waited - 1))
        cloud.answer()
        try await reading.value
        #expect(try await listening.words.next()?.text == "from the cloud")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(3, 63), (60, 120), (300, 360)])
    func aCloudStillSilentAfterTheTimeOfTheSoundIsGivenUp(seconds: Int, waited: Int) async throws {
        let (cloud, _, reading) = try await Self.dictating(seconds)
        cloud.pass(.seconds(waited))
        // The time limit cancels this test, not the reading: without passing it on, a wait with no end would hang the run.
        _ = await withTaskCancellationHandler {
            await #expect(throws: OfflineSpeechToText.nobodyHears) { try await reading.value }
        } onCancel: { reading.cancel() }
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingDoesNotWaitForALongDictation() async throws {
        let (_, listening, reading) = try await Self.dictating(300)
        reading.cancel()
        await listening.session.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
    }
}
