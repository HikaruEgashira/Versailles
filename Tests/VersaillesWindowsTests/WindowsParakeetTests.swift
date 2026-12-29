import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
#if canImport(VersaillesLinux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

@Suite(.timeLimit(.minutes(5))) struct WindowsParakeetTests {
    static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    static func chunk(_ values: [Int16], format: AudioFormat = format) -> AudioChunk {
        AudioChunk(format: format, data: values.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: 0)
    }

    static func heard(locale: String = "pt-BR", by hear: @escaping @Sendable ([AudioChunk]) async throws -> String) async throws -> [Transcript] {
        let provider = WindowsParakeetProvider(hear: hear, reserve: Reserve())
        let session = try await provider.makeSession(locale: locale, format: format)
        try await session.append(chunk([0, 9_000, -9_000]))
        try await session.finishInput()
        await session.cancel()
        return try await session.transcripts.reduce(into: []) { $0.append($1) }
    }

    @Test func parakeetAnswersFirst() async throws {
        let heard = try await Self.heard { _ in "minimiza tudo" }
        #expect(heard.map(\.text) == ["minimiza tudo"])
        #expect(heard.first?.isFinal == true)
        #expect(heard.first?.providerID == "windows-parakeet")
    }

    @Test func theOtherRecognizerTakesTheSameAudioWhenItFails() async throws {
        let heard = try await Self.heard { _ in throw VersaillesError.providerUnavailable("loading") }
        #expect(heard.map(\.text) == ["reserva 6"])
    }

    @Test func aLanguageItDoesNotKnowGoesToTheOther() async throws {
        #expect(try await Self.heard(locale: "ja-JP") { _ in "?" }.map(\.text) == ["reserva 6"])
    }

    @Test func noWordsIsNotAFailure() async throws {
        #expect(try await Self.heard { _ in "" }.isEmpty)
    }

    @Test func channelsBecomeOne() {
        let stereo = AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmInt16)
        let samples = WindowsParakeet.mono([Self.chunk([16_384, 0, -16_384, -16_384], format: stereo)], channels: 2)
        #expect(samples == [0.25, -0.5])
    }

    @Test func withoutAnotherRecognizerItStillHears() async throws {
        let alone = WindowsParakeetProvider(hear: { _ in "abre o YouTube" }, reserve: nil)
        let session = try await alone.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(Self.chunk([9_000]))
        try await session.finishInput()
        await session.cancel()
        #expect(try await session.transcripts.reduce(into: []) { $0.append($1.text) } == ["abre o YouTube"])
        await #expect(throws: VersaillesError.self) { try await alone.makeSession(locale: "ja-JP", format: Self.format) }
    }

    @Test func withoutAnotherRecognizerAFailureIsTold() async throws {
        let alone = WindowsParakeetProvider(hear: { _ in throw VersaillesError.providerUnavailable("broken") }, reserve: nil)
        let session = try await alone.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(Self.chunk([9_000]))
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
    }

    @Test("a sound shorter than a second is read with silence after it, as on the Mac", arguments: [16_000, 48_000])
    func aShortSoundIsFilledToOneSecond(rate: Int) async throws {
        let given = Locked<[[Float]]>([])
        var hooks = FakeNativeState().hooks
        hooks.read = { _, samples, _ in
            given.update { $0.append(samples) }
            return .init(text: "para", confidence: nil, wordMarks: [0, samples.count], wordMinLogProbs: nil)
        }
        let engine = WindowsParakeet(folder: URL(fileURLWithPath: "fake"), keepLoaded: { true }, personalWords: { PersonalWords() }, hooks: hooks)
        let format = AudioFormat(sampleRate: Double(rate), channelCount: 1, encoding: .pcmInt16)
        for frames in [rate / 2, rate * 2] {
            let said = [Int16](repeating: 8_192, count: frames)
            #expect(try await engine.words(in: [Self.chunk(said, format: format)]) == "para")
        }
        let half = try #require(given.value.first), long = try #require(given.value.last)
        #expect(half == [Float](repeating: 0.25, count: rate / 2) + [Float](repeating: 0, count: rate / 2))
        #expect(long == [Float](repeating: 0.25, count: rate * 2))
        #expect(try await engine.read([Float](repeating: 0.25, count: 8_000)).wordMarks == [0, 8_000])
    }

    @Test func threadCountIsClampedBetweenTwoAndFour() {
        #expect(WindowsParakeet.threadCount(cores: 1) == 2)
        #expect(WindowsParakeet.threadCount(cores: 2) == 2)
        #expect(WindowsParakeet.threadCount(cores: 4) == 2)
        #expect(WindowsParakeet.threadCount(cores: 6) == 3)
        #expect(WindowsParakeet.threadCount(cores: 8) == 4)
        #expect(WindowsParakeet.threadCount(cores: 16) == 4)
    }

    @Test func onDeviceProviderNeverCallsReserveAndEmitsLivePartialsAndWordTimes() async throws {
        let engine = FakeTranscriber(reading: ParakeetReading(text: "abre as notas", confidence: 0.92, wordMarks: [1_600, 4_800, 9_600]))
        let onDevice = WindowsOnDeviceParakeetProvider(inference: engine)
        #expect((onDevice as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing)
        let withReserve = WindowsParakeetProvider(inference: engine, reserve: Reserve())
        #expect(!((withReserve as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing))

        let session = try await onDevice.makeSession(locale: "pt-BR", format: Self.format)
        #expect(session.marksPauses)
        var iterator = session.transcripts.makeAsyncIterator()
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 1_000_000_000))
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 1_500_000_000))
        let partial = try #require(try await iterator.next())
        #expect(!partial.isFinal && partial.text == "abre as notas")
        try await session.finishInput()
        let final = try #require(try await iterator.next())
        #expect(final.isFinal && final.wordTimes == [600_000_000, 800_000_000, 1_100_000_000])
        await session.cancel()

        // Failure on the local-only form surfaces directly and never goes anywhere else.
        let failing = WindowsOnDeviceParakeetProvider(inference: FakeTranscriber(shouldFail: true))
        let failSession = try await failing.makeSession(locale: "pt-BR", format: Self.format)
        try await failSession.append(Self.loudChunk(frames: 1_600, endNanos: 100_000_000))
        await #expect(throws: VersaillesError.self) { try await failSession.finishInput() }
        await failSession.cancel()
        await #expect(throws: VersaillesError.self) { try await failing.makeSession(locale: "ja-JP", format: Self.format) }
    }

    @Test func requestProviderEmitsPartialsAndWordTimesAndCallsReserveOnlyOnFailure() async throws {
        // Silence (empty final) is a valid reading and must NOT leak audio to the reserve.
        let quietReserve = CountingReserve()
        let silent = WindowsParakeetProvider(inference: FakeTranscriber(reading: ParakeetReading(text: "")), reserve: quietReserve)
        let silentSession = try await silent.makeSession(locale: "pt-BR", format: Self.format)
        try await silentSession.append(Self.loudChunk(frames: 1_600, endNanos: 100_000_000))
        try await silentSession.finishInput()
        await silentSession.cancel()
        #expect(try await silentSession.transcripts.reduce(into: []) { $0.append($1) }.isEmpty)
        #expect(await quietReserve.sessions == 0)

        // Normal speech gets partials and word times without calling the reserve.
        let unusedReserve = CountingReserve()
        let live = WindowsParakeetProvider(
            inference: FakeTranscriber(reading: ParakeetReading(text: "abre o notas", confidence: 0.88, wordMarks: [0, 8_000, 16_000])),
            reserve: unusedReserve
        )
        let liveSession = try await live.makeSession(locale: "pt-BR", format: Self.format)
        #expect(liveSession.marksPauses)
        var it = liveSession.transcripts.makeAsyncIterator()
        try await liveSession.append(Self.loudChunk(frames: 16_000, endNanos: 2_000_000_000))
        let partial = try #require(try await it.next())
        #expect(!partial.isFinal && partial.text == "abre o notas")
        try await liveSession.finishInput()
        let final = try #require(try await it.next())
        #expect(final.isFinal && final.wordTimes == [1_000_000_000, 1_500_000_000, 2_000_000_000])
        await liveSession.cancel()
        #expect(await unusedReserve.sessions == 0)

        // Real error falls back to the reserve with the utterance audio.
        let usedReserve = CountingReserve()
        let broken = WindowsParakeetProvider(inference: FakeTranscriber(shouldFail: true), reserve: usedReserve)
        let brokenSession = try await broken.makeSession(locale: "pt-BR", format: Self.format)
        try await brokenSession.append(Self.chunk([0, 9_000, -9_000]))
        try await brokenSession.finishInput()
        await brokenSession.cancel()
        #expect(try await brokenSession.transcripts.reduce(into: []) { $0.append($1.text) } == ["reserva 6"])
        #expect(await usedReserve.sessions == 1)
    }

    @Test func windowsConverterDownsamplesStereo48kHzInto16kHzMono() async throws {
        let stereo48k = AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmInt16)
        let counter = SampleCountTranscriber()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: stereo48k, providerID: "windows-parakeet", inference: counter)
        let frames = [Int16](repeating: 8_000, count: 4_800 * 2)
        try await session.append(Self.chunk(frames, format: stereo48k))
        try await session.finishInput()
        await session.cancel()
        #expect(await counter.counts == [1_600])
    }

    @Test func shortcutPrewarmingLoadsTheLocalModelThroughTheProvider() async {
        let state = FakeNativeState()
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49-prewarm"),
            keepLoaded: { false }, hooks: state.hooks
        )
        let provider = WindowsParakeetProvider(inference: engine, reserve: nil)
        #expect((provider as any SpeechToTextProvider) is any SpeechPrewarming)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 1 && engine.isLoaded)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 1, "a model already in memory is not loaded again")
        await state.timer.runOut()
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(!engine.isLoaded)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 2 && state.unloads == 1 && engine.isLoaded)
    }

    @Test func idleUnloadReleasesModelAndReloadsOnNextUse() async throws {
        let state = FakeNativeState()
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49"),
            keepLoaded: { false },
            hooks: state.hooks
        )
        #expect(await engine.waitUntilLoaded())
        #expect(state.loads == 1 && state.unloads == 0 && engine.isLoaded && engine.hasUnloadScheduled)
        await state.timer.runOut()
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(state.unloads == 1 && !engine.isLoaded && !engine.hasUnloadScheduled)
        let text = try await engine.words(in: [Self.loudChunk(frames: 1_600, endNanos: 100_000_000)])
        // The timer is armed again after the answer is given: this waits for the engine's queue to get there.
        _ = await engine.waitUntilLoaded()
        #expect(text == "olá" && state.loads == 2 && engine.isLoaded && engine.hasUnloadScheduled)
    }

    @Test func keepLoadedPreventsIdleUnloadAndResidencyChangeAppliesImmediately() async throws {
        let state = FakeNativeState()
        state.keep = true
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49-keep"),
            keepLoaded: { state.keep },
            hooks: state.hooks
        )
        #expect(await engine.waitUntilLoaded())
        #expect(!engine.hasUnloadScheduled)
        #expect(state.unloads == 0 && engine.isLoaded)

        // Turning it off arms the one-shot unload.
        state.keep = false
        engine.residencyChanged()
        #expect(engine.hasUnloadScheduled)
        await state.timer.runOut()
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(state.unloads == 1 && !engine.isLoaded)

        // Reload, arm unload, then turn keepLoaded back on to cancel it.
        _ = try await engine.words(in: [Self.loudChunk(frames: 1_600, endNanos: 100_000_000)])
        _ = await engine.waitUntilLoaded()
        #expect(engine.hasUnloadScheduled)
        state.keep = true
        engine.residencyChanged()
        #expect(!engine.hasUnloadScheduled)
        #expect(!state.timer.isWaiting, "the timer that was armed is cancelled")
        #expect(state.unloads == 1 && engine.isLoaded)
    }

    @Test func personalWordsSoundFixerReplacesMisheardUncertainNamesOnly() {
        let list = PersonalWords(["Discord", "GitHub", "Supabase"])
        // Uncertain mishearing -> fixed, preserving punctuation.
        #expect(PersonalWordsSoundFixer.fix("abre o discorde, por favor.", words: list, wordMinLogProbs: [-0.01, -0.02, -0.60, -0.01, -0.01])
                == "abre o Discord, por favor.")
        // Confident similar word ("discorda") -> untouched.
        #expect(PersonalWordsSoundFixer.fix("ela discorda disso", words: list, wordMinLogProbs: [-0.01, -0.01, -0.01])
                == "ela discorda disso")
        // Split proper name -> joined and fixed when uncertain.
        #expect(PersonalWordsSoundFixer.fix("vai pro git hub", words: list, wordMinLogProbs: [-0.01, -0.01, -0.4, -0.3])
                == "vai pro GitHub")
        // Short common word must not turn into a personal name.
        #expect(PersonalWordsSoundFixer.fix("aumenta o som", words: PersonalWords(["Zoom"])) == "aumenta o som")
        // Tie between two personal words -> untouched.
        let tied = PersonalWords(["Marla", "Marli"])
        #expect(PersonalWordsSoundFixer.fix("liga pra marle", words: tied, wordMinLogProbs: [-0.01, -0.01, -0.8]) == "liga pra marle")
    }

#if os(Windows)
    @Test func heardLanguageUsesWindowsDetectorConservatively() {
        let brazilian = HeardLanguage.spoken(preferredLanguages: ["pt-BR"], locale: "pt-BR")
        // Unambiguously foreign phrases (none of Windows ELS candidates match pt/en).
        #expect(HeardLanguage.isForeign("Va bene così", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Да, конечно", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Ναι", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Versailles, c'est pas vrai", spoken: brazilian))
        // Real Portuguese/English orders and foreign titles must never be discarded.
        #expect(!HeardLanguage.isForeign("Role a página para baixo.", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Toca La Vie en Rose", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Scroll the page down", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Abre o Spotify", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Escreve merci beaucoup pour tout", spoken: brazilian))
        // Language enabled by the person is accepted.
        let withItalian = HeardLanguage.spoken(preferredLanguages: ["pt-BR", "it-IT"], locale: "pt-BR")
        #expect(!HeardLanguage.isForeign("Va bene così", spoken: withItalian))
    }
#endif

    @Test func wordsEndpointSeesPausesFromWindowsParakeetProvider() async throws {
        // Complete utterance gets marked pause via ParakeetSpeechSession; WordsEndpoint uses marksPauses=true.
        let engine = FakeTranscriber(reading: ParakeetReading(text: "abre as notas", confidence: 0.9, wordMarks: [0, 3_200, 8_000]))
        let provider = WindowsParakeetProvider(inference: engine, reserve: nil)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        #expect(session.marksPauses)
        var it = session.transcripts.makeAsyncIterator()
        try await session.append(Self.chunk([Int16](repeating: 30, count: 1_600)))
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 500_000_000))
        try await session.append(Self.chunk([Int16](repeating: 30, count: 3_200)))
        let pausePartial = try #require(try await it.next())
        #expect(!pausePartial.isFinal && pausePartial.endsSegment)
        await session.cancel()
    }

    // MARK: Past three minutes

    private static let second = 16_000

    /// Made once: sample by sample, it is most of what these tests cost.
    private static let noise: [Float] = {
        var state: UInt64 = 88_172_645_463_325_252
        return (0..<longest * second).map { _ in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Float(state % 2_001) / 1_000 - 1) * 0.2
        }
    }()
    private static let longest = 212

    /// As loud as a voice, the same every time, with nearly nothing for 0.4 s from each of the seconds in `pauses`.
    private static func voice(seconds: Double, pauses: [Double] = [], rate: Int = second) -> [Float] {
        var samples = Array(noise.prefix(Int(seconds * Double(rate))))
        for pause in pauses where pause + 0.4 < seconds {
            for index in Int(pause * Double(rate))..<Int((pause + 0.4) * Double(rate)) { samples[index] *= 0.01 }
        }
        return samples
    }

    /// The engine over `given`, which gets the samples of every reading. `answer`: what the model says of one, by its number.
    /// `second`: the same for the second engine; without it, that one fails. `wholeSeconds`: nil is what the app has.
    private static func engine(
        _ given: Locked<[[Float]]>, state: FakeNativeState = FakeNativeState(),
        keepLoaded: Bool = true, words: PersonalWords = PersonalWords(), wholeSeconds: Int? = 30, folder: String = "fake-long",
        answer: @escaping @Sendable (_ reading: Int, _ samples: [Float]) -> WindowsParakeet.NativeResult? = { _, samples in
            .init(text: "w\(samples.count)", confidence: 0.9, wordMarks: [0, samples.count], wordMinLogProbs: [-0.01])
        },
        second: @escaping @Sendable (_ reading: Int, _ samples: [Float]) -> WindowsParakeet.NativeResult? = { _, _ in nil },
        verify: (@Sendable () -> Bool)? = nil, onLoadFailed: (@Sendable () -> Void)? = nil
    ) -> WindowsParakeet {
        var hooks = state.hooks
        hooks.read = { engine, samples, _ in
            let reading = given.update { $0.append(samples); return $0.count - 1 }
            return engine == state.second ? second(reading, samples) : answer(reading, samples)
        }
        let folder = URL(fileURLWithPath: folder)
        guard let wholeSeconds else { return WindowsParakeet(folder: folder, keepLoaded: { true }, personalWords: { words }, hooks: hooks) }
        return WindowsParakeet(folder: folder, wholeSeconds: wholeSeconds, keepLoaded: { keepLoaded },
                               personalWords: { words }, verify: verify, onLoadFailed: onLoadFailed, hooks: hooks)
    }

    /// `partials`: up to 30 s, as in the app. Without them every reading before the release is a piece read ahead.
    private static func session(_ engine: WindowsParakeet, partials: Bool = false) -> ParakeetSpeechSession {
        var policy = ParakeetPartialPolicy.standard
        if !partials {
            policy.maximumAudio = .zero
            // No rest between two pieces: it is counted in sound still to come.
            policy.loadFactor = 0
        }
        return ParakeetSpeechSession(locale: "pt-BR", format: floats, providerID: "windows-parakeet", inference: engine, partials: policy)
    }

    private static let floats = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)

    /// One second at a time.
    private static func say(_ audio: ArraySlice<Float>, to session: any SpeechToTextSession) async throws {
        for start in stride(from: audio.startIndex, to: audio.endIndex, by: second) {
            let data = audio[start..<min(audio.endIndex, start + second)].withUnsafeBytes { Data($0) }
            try await session.append(AudioChunk(format: floats, data: data, hostTimeNanos: UInt64(start + second) * 62_500))
        }
    }

    /// Until `came`; meanwhile the session looks again at what is due. An empty chunk also says when the audio so far ended: `said` samples.
    /// No deadline of its own: on a busy computer a look can wait past 5 s, so only the suite's `.timeLimit` ends a wait that never finishes.
    private static func wait(_ session: any SpeechToTextSession, said: Int, until came: () -> Bool) async throws {
        while !Task.isCancelled {
            try await session.append(AudioChunk(format: floats, data: Data(), hostTimeNanos: UInt64(said) * 62_500))
            if came() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(came())
    }

    /// The same looks with nothing to wait for, and so with no limit of time: on a busy computer they alone took over 5 s.
    private static func look(_ session: any SpeechToTextSession, said: Int) async throws {
        for _ in 0...20 {
            try await session.append(AudioChunk(format: floats, data: Data(), hostTimeNanos: UInt64(said) * 62_500))
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private static func finals(_ session: any SpeechToTextSession) async throws -> [Transcript] {
        await session.cancel()
        return try await session.transcripts.reduce(into: []) { if $1.isFinal { $0.append($1) } }
    }

    @Test(arguments: [29.0, 100, 180])
    func upToThreeMinutesIsOneReadingOfTheSameSamplesAtTheRelease(seconds: Double) async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), audio = Self.voice(seconds: seconds, pauses: [5, 21, 47])
        // All the sound after the last word has no words.
        let session = Self.session(Self.engine(given, state: state, wholeSeconds: nil) { _, _ in
            .init(text: "um  dois", confidence: 0.7, wordMarks: [8, 16, 24], wordMinLogProbs: [-0.01, -0.01])
        })
        try await Self.say(audio[...], to: session)
        try await Self.look(session, said: audio.count)
        #expect(given.value.isEmpty)
        try await session.finishInput()
        #expect(given.value == [audio] && state.secondLoads == 0)
        let final = try #require(try await Self.finals(session).first)
        #expect(final.text == "um  dois" && final.confidence == 0.7 && final.wordTimes == [8, 16, 24].map { $0 * 62_500 })
    }

    @Test func oneSamplePastThreeMinutesItIsReadInPieces() async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 180) + [0]
        _ = try await Self.engine(given, wholeSeconds: nil).read(audio)
        #expect(given.value.count > 1 && Array(given.value.joined()) == audio)
    }

    @Test func pastThreeMinutesThePiecesAreReadFromTheStartWhileThePersonSpeaks() async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 185, pauses: [24, 47])
        let session = Self.session(Self.engine(given, wholeSeconds: nil))
        try await Self.say(audio[..<(180 * Self.second)], to: session)
        #expect(given.value.isEmpty)
        try await Self.say(audio[(180 * Self.second)...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.joined().count >= audio.count - 30 * Self.second }
        let ahead = given.value
        #expect((24.0...24.4).contains(Double(ahead[0].count) / Double(Self.second)))
        try await session.finishInput()
        #expect(given.value.count == ahead.count + 1 && Array(given.value.joined()) == audio)
        await session.cancel()
    }

    @Test("a long one is read in pieces cut where it is quiet, each sample once", arguments: [8_000, 16_000])
    func longAudioIsCutAtThePauses(rate: Int) async throws {
        let given = Locked<[[Float]]>([]), engine = Self.engine(given)
        let audio = Self.voice(seconds: 70, pauses: [5, 24, 40, 47], rate: rate).map { ($0 * 32_768).rounded() / 32_768 }
        let format = AudioFormat(sampleRate: Double(rate), channelCount: 1, encoding: .pcmInt16)
        _ = try await engine.words(in: [Self.chunk(audio.map { Int16($0 * 32_768) }, format: format)])
        #expect(Array(given.value.joined()) == audio)
        let ends = given.value.reduce(into: [0]) { $0.append($0.last! + $1.count) }.dropFirst().map { Double($0) / Double(rate) }
        try #require(ends.count == 3)
        #expect((24...24.4).contains(ends[0]) && (47...47.4).contains(ends[1]) && ends[2] == 70)
    }

    @Test func withoutAPauseNoPieceIsLongerThanThirtySecondsNorShorterThanOne() async throws {
        for seconds in [30.001, 61, 125] {
            let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: seconds)
            _ = try await Self.engine(given).read(audio)
            #expect(Array(given.value.joined()) == audio)
            #expect(given.value.count > 1 && given.value.allSatisfy { (Self.second...30 * Self.second).contains($0.count) })
        }
    }

    @Test func inExactSilenceTheCutKeepsAwayFromTheWordsOnBothSides() async throws {
        // Speech up to 22 s and again from 26 s: every 0.3 s between them is as quiet as the others.
        var audio = Self.voice(seconds: 40)
        for index in 22 * Self.second..<26 * Self.second { audio[index] = 0 }
        let given = Locked<[[Float]]>([])
        _ = try await Self.engine(given).read(audio)
        #expect(given.value.count == 2 && Array(given.value.joined()) == audio)
        #expect(abs(Double(given.value[0].count) / Double(Self.second) - 24) < 0.02)
    }

    @Test func piecesAreReadBeforeTheReleaseAndTheFinalReadsOnlyTheRest() async throws {
        let given = Locked<[[Float]]>([]), session = Self.session(Self.engine(given)), audio = Self.voice(seconds: 70, pauses: [24, 47])
        try await Self.say(audio[..<(31 * Self.second)], to: session)
        try await Self.wait(session, said: 31 * Self.second) { given.value.count == 1 }
        try await Self.say(audio[(31 * Self.second)...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.count == 2 }
        try await session.finishInput()
        #expect(given.value.count == 3 && Array(given.value.joined()) == audio)
        let whole = try await Self.engine(Locked([])).read(audio)
        let final = try #require(try await Self.finals(session).first)
        #expect(final.text == whole.text && final.confidence == whole.confidence)
        #expect(final.wordTimes == whole.wordMarks.map { UInt64($0) * 62_500 })
    }

    @Test func inTheAppThePartialsEndAndThePiecesBegin() async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 40, pauses: [24])
        let session = try await WindowsParakeetProvider(inference: Self.engine(given), reserve: nil)
            .makeSession(locale: "pt-BR", format: Self.floats)
        try await Self.say(audio[..<(31 * Self.second)], to: session)
        // The partials end at whole seconds.
        try await Self.wait(session, said: 31 * Self.second) { given.value.last.map { $0.count % Self.second != 0 } ?? false }
        let before = given.value
        try await Self.say(audio[(31 * Self.second)...], to: session)
        try await session.finishInput()
        #expect(given.value.count == before.count + 1)
        #expect(try #require(before.last) + #require(given.value.last) == audio)
        #expect(try await Self.finals(session).count == 1)
    }

    @Test func aPieceBeingReadAtTheReleaseIsNotReadAgain() async throws {
        let given = Locked<[[Float]]>([]), gate = DispatchSemaphore(value: 0), audio = Self.voice(seconds: 40, pauses: [24])
        let session = Self.session(Self.engine(given) { reading, _ in
            if reading == 0 { gate.wait() }
            return .init(text: "p\(reading)", confidence: nil, wordMarks: [], wordMinLogProbs: nil)
        })
        try await Self.say(audio[...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.count == 1 }
        let release = Task { try await session.finishInput() }
        // Once the release has begun, no more sound is taken.
        let silence = AudioChunk(format: Self.floats, data: Data(), hostTimeNanos: UInt64(audio.count) * 62_500)
        await pollWhile { (try? await session.append(silence)) != nil }
        await #expect(throws: VersaillesError.self) { try await session.append(silence) }
        gate.signal()
        try await release.value
        #expect(given.value.count == 2 && Array(given.value.joined()) == audio)
        #expect(try await Self.finals(session).map(\.text) == ["p0 p1"])
    }

    @Test func aPieceThatFailsAheadIsReadByTheFinal() async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 40, pauses: [24])
        let session = Self.session(Self.engine(given) { reading, _ in
            reading == 0 ? nil : .init(text: "p\(reading)", confidence: nil, wordMarks: [], wordMinLogProbs: nil)
        })
        try await Self.say(audio[...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.count == 1 }
        try await session.finishInput()
        #expect(given.value.count == 3 && given.value[0] == given.value[1])
        #expect(Array(given.value.dropFirst().joined()) == audio)
        #expect(try await Self.finals(session).map(\.text) == ["p1 p2"])
    }

    @Test func aPieceThatFailsAheadIsReadAgainThirtySecondsLater() async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 212)
        let session = Self.session(Self.engine(given, wholeSeconds: nil) { reading, samples in
            reading == 0 ? nil : .init(text: "p", confidence: nil, wordMarks: [0, samples.count], wordMinLogProbs: nil)
        })
        try await Self.say(audio[..<(181 * Self.second)], to: session)
        try await Self.wait(session, said: 181 * Self.second) { given.value.count == 1 }
        try await Self.say(audio[(181 * Self.second)..<(210 * Self.second)], to: session)
        try await Self.look(session, said: 210 * Self.second)
        #expect(given.value.count == 1)
        try await Self.say(audio[(210 * Self.second)...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.count > 1 }
        #expect(given.value[1] == given.value[0])
        await session.cancel()
    }

    @Test func whenAPieceOfTheFinalFailsTheOtherRecognizerTakesAllTheAudio() async throws {
        let given = Locked<[[Float]]>([]), engine = Self.engine(given) { reading, _ in
            reading == 0 ? .init(text: "metade", confidence: nil, wordMarks: [], wordMinLogProbs: nil) : nil
        }
        let provider = WindowsParakeetProvider(inference: engine, reserve: Reserve(), livePartials: false)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        let said = Self.voice(seconds: 40, pauses: [24]).map { Int16($0 * 32_767) }
        try await session.append(Self.chunk(said))
        try await session.finishInput()
        #expect(given.value.count == 2)
        #expect(try await Self.finals(session).map(\.text) == ["reserva \(said.count * 2)"])
    }

    @Test func whatWasReadStaysWhenTheModelLeavesTheMemory() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), audio = Self.voice(seconds: 40, pauses: [24])
        let engine = Self.engine(given, state: state, keepLoaded: false)
        let session = Self.session(engine)
        try await Self.say(audio[...], to: session)
        try await Self.wait(session, said: audio.count) { given.value.count == 1 }
        // The timer is armed at the end of the reading, on the engine's queue.
        _ = await engine.waitUntilLoaded()
        await state.timer.runOut()
        await pollWhile(every: .milliseconds(10)) { engine.isLoaded }
        let loads = state.loads
        try await session.finishInput()
        #expect(state.loads == loads + 1)
        #expect(given.value.count == 2 && Array(given.value.joined()) == audio)
        await session.cancel()
    }

    @Test func aCancelledReadingStopsAtTheEndOfThePiece() async throws {
        let given = Locked<[[Float]]>([]), gate = DispatchSemaphore(value: 0)
        let engine = Self.engine(given) { _, _ in
            gate.wait()
            return .init(text: "p", confidence: nil, wordMarks: [], wordMinLogProbs: nil)
        }
        let reading = Task { try await engine.read(Self.voice(seconds: 90)) }
        await pollWhile { given.value.isEmpty }
        reading.cancel()
        for _ in 0..<4 { gate.signal() }
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(given.value.count == 1)
    }

    @Test func thePiecesBecomeOneReading() async throws {
        func read(_ answers: [WindowsParakeet.NativeResult], words: [String] = [], spoken: Double = 60) async throws -> (ParakeetReading, cut: Int) {
            let given = Locked<[[Float]]>([])
            let engine = Self.engine(given, words: PersonalWords(words)) { reading, _ in answers[reading] }
            var audio = Self.voice(seconds: answers.count > 2 ? 60 : 40, pauses: [24, 47])
            for index in audio.indices.dropFirst(Int(spoken * Double(Self.second))) { audio[index] = 0 }
            let reading = try await engine.read(audio)
            #expect(given.value.count == answers.count)
            return (reading, given.value[0].count)
        }
        let first = WindowsParakeet.NativeResult(text: "vai pro git", confidence: 0.9, wordMarks: [0, 8_000, 16_000, 480_000],
                                                 wordMinLogProbs: [-0.01, -0.01, -0.4])
        var second = WindowsParakeet.NativeResult(text: "hub agora mesmo", confidence: 0.5, wordMarks: [100, 4_000, 6_000, 480_000],
                                                  wordMinLogProbs: [-0.3, -0.01, -0.01])

        let (plain, cut) = try await read([first, second])
        #expect(plain.text == "vai pro git hub agora mesmo")
        #expect(plain.wordMarks == [0, 8_000, 16_000, cut + 100, cut + 4_000, cut + 6_000, 40 * Self.second], "one end, the last")
        let letters = (Double(first.text.count), Double(second.text.count))
        #expect(abs(try #require(plain.confidence) - (0.9 * letters.0 + 0.5 * letters.1) / (letters.0 + letters.1)) < 1e-9)
        #expect(try await read([first, second], words: ["GitHub"]).0.text == "vai pro GitHub agora mesmo", "a name on both sides of the cut")

        // A piece with no words in it adds nothing and takes nothing away.
        let silence = WindowsParakeet.NativeResult(text: "", confidence: nil, wordMarks: [], wordMinLogProbs: nil)
        let (around, end) = try await read([first, silence, silence], words: ["Gite"], spoken: 24)
        #expect(around.text == PersonalWordsSoundFixer.fix(first.text, words: PersonalWords(["Gite"]), wordMinLogProbs: first.wordMinLogProbs))
        #expect(around.wordMarks == [0, 8_000, 16_000, end] && around.confidence == 0.9)

        // What one piece does not say, nobody says of the whole.
        second.wordMarks = []
        second.confidence = nil
        let (unplaced, _) = try await read([first, second])
        #expect(unplaced.wordMarks.isEmpty && unplaced.confidence == nil && unplaced.text == plain.text)
    }

    // MARK: Speech that came back with no words

    /// What the engine says of `said`, each word with the second it starts at, until `end`. A number has no mark of its own.
    private static func words(_ said: [(String, Double)], end: Double, log: Float = -0.01) -> WindowsParakeet.NativeResult {
        let marked = said.filter { $0.0.first?.isNumber != true }
        return .init(text: said.map(\.0).joined(separator: " "), confidence: said.isEmpty ? nil : 0.9,
                     wordMarks: said.isEmpty ? [] : (marked.map(\.1) + [end]).map { Int($0 * Double(second)) },
                     wordMinLogProbs: said.isEmpty ? nil : marked.map { _ in log })
    }

    /// `text`, a word each half second.
    private static func said(_ text: String, from start: Double) -> [(String, Double)] {
        text.split(separator: " ").enumerated().map { (String($0.element), start + Double($0.offset) / 2) }
    }

    private static let before = "um dois três quatro cinco seis sete oito", after = "nove dez onze doze treze catorze quinze dezesseis"
    private static let lost = "a frase que faltava toda aqui dentro sim"

    /// Reads `speech`. The first reading of its first piece says nothing of 10–14. `second`: what the other engine says, by its number.
    private static func readLosing(
        _ given: Locked<[[Float]]>, state: FakeNativeState = FakeNativeState(), lost: Bool = true, first: String = before, log: Float = -0.01,
        second: @escaping @Sendable (_ reading: Int) -> WindowsParakeet.NativeResult?
    ) async throws -> String {
        let readings = Locked(0)
        return try await engine(given, state: state, answer: { reading, samples in
            reading == 0 ? words(said(first, from: 0) + said(after, from: 14), end: 18, log: log) : words([("fim", 0)], end: Double(samples.count) / Double(Self.second))
        }, second: { _, _ in second(readings.update { $0 += 1; return $0 - 1 }) }).read(speech(lost: lost)).text
    }

    /// 40 s with speech in 0–4, 14–18 and 24.4–40 and, when `lost`, in 10–14.
    private static func speech(lost: Bool = true) -> [Float] {
        var audio = voice(seconds: 40)
        for quiet in [4..<10, 18..<24] + (lost ? [] : [10..<14]) {
            for index in quiet.lowerBound * second..<quiet.upperBound * second { audio[index] *= 0.01 }
        }
        return audio
    }

    @Test func speechThatCameBackWithNoWordsIsReadByTheSecondEngineAndGoesWhereItWasSaid() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState()
        let text = try await Self.readLosing(given, state: state) { _ in
            Self.words([("Um", 0), ("Oito.", 3.5)] + Self.said(Self.lost, from: 10) + [("Nove", 14)], end: 18)
        }
        #expect(text == "\(Self.before) \(Self.lost) \(Self.after) fim")
        #expect(given.value.count == 3 && given.value[1] == given.value[0] && state.secondLoads == 1)
    }

    /// Punctuation has no time of its own: the engine gives the text and no mark.
    @Test func aPieceThatCameBackAsAFullStopIsReadByTheSecondEngine() async throws {
        let given = Locked<[[Float]]>([]), readings = Locked(0)
        let text = try await Self.engine(given, answer: { reading, samples in
            reading == 0 ? .init(text: ".", confidence: 0.4, wordMarks: [], wordMinLogProbs: nil)
                : Self.words([("fim", 0)], end: Double(samples.count) / Double(Self.second))
        }, second: { _, _ in
            readings.update { $0 += 1 }
            return Self.words(Self.said(Self.lost, from: 10), end: 14)
        }).read(Self.speech()).text
        #expect(text == "\(Self.lost) fim" && readings.value > 0)
    }

    @Test func whatIsStillMissingIsReadWithTheSoundAroundThePiece() async throws {
        let given = Locked<[[Float]]>([]), half = Self.lost.split(separator: " ").count / 2
        let text = try await Self.readLosing(given) { reading in
            let lost = Self.said(Self.lost, from: 10)
            // The first time only the start of it. The second one goes on after the end of the piece: that is for the next.
            return Self.words(reading == 0 ? Array(lost[..<half].map { ($0.0, $0.1 - 0.25 * ($0.1 - 10)) }) : lost + Self.said("isto é da outra", from: 24.5), end: 29)
        }
        #expect(text == "\(Self.before) \(Self.lost) \(Self.after) fim")
        #expect(given.value.count == 4 && given.value[2] == Array(Self.speech()[..<(30 * Self.second)]))
    }

    @Test func theLastPieceIsReadAgainWithTheSoundBeforeIt() async throws {
        // The last piece starts near 24 s, and nothing is said of 28 s on.
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 40, pauses: [24])
        let text = try await Self.engine(given, answer: { reading, samples in
            let length = Double(samples.count) / Double(Self.second)
            return Self.words(reading == 0 ? [("começo", 0)] : Self.said(Self.before, from: 0) + [("fim", length - 0.2)], end: length)
        }, second: { reading, _ in
            // The 30 s start at 10 s.
            reading == 2 ? Self.words([], end: 0) : Self.words([("começo", 0)] + Self.said(Self.lost, from: 20), end: 24)
        }).read(audio).text
        #expect(text == "começo \(Self.before) \(Self.lost) fim")
        #expect(given.value.count == 4 && given.value[3] == Array(audio.suffix(30 * Self.second)))
    }

    @Test("the second engine reads a piece, the 30 s that end with it and the 30 s that begin with it", arguments: [true, false])
    func whereTheSecondEngineLooks(ahead: Bool) async throws {
        let given = Locked<[[Float]]>([]), audio = Self.voice(seconds: 70, pauses: [24, 47]), first = Locked(0)
        let engine = Self.engine(given, answer: { _, samples in
            // Nothing is said of most of the second piece.
            let piece = first.update { $0 += 1; return $0 }
            return Self.words([("p\(piece)", 0)], end: piece == 2 ? 1 : Double(samples.count) / Double(Self.second))
        }, second: { _, _ in Self.words([], end: 0) })
        if ahead {
            let session = Self.session(engine)
            try await Self.say(audio[...], to: session)
            try await Self.wait(session, said: audio.count) { given.value.count == 5 }
            try await session.finishInput()
            await session.cancel()
        } else {
            _ = try await engine.read(audio)
        }
        let read = given.value, window = 30 * Self.second
        try #require(read.count == 6)
        let start = read[0].count, end = start + read[1].count
        #expect(read[2] == read[1] && read[3] == Array(audio[(end - window)..<end]) && read[4] == Array(audio[start..<start + window]))
        #expect(read[0] + read[1] + read[5] == audio)
    }

    @Test func aPauseDoesNotOpenTheSecondEngine() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState()
        let text = try await Self.readLosing(given, state: state, lost: false) { _ in Self.words(Self.said("isto ninguém disse aqui", from: 11), end: 13) }
        #expect(given.value.count == 2 && state.secondLoads == 0 && !text.contains("ninguém"))
    }

    @Test(arguments: [("thank you", -0.6), ("yeah", 0), ("i'm not going to be able to do that", -1.2)] as [(String, Float)])
    func whatNoiseSoundsLikeDoesNotGoIn(words: String, log: Float) async throws {
        let given = Locked<[[Float]]>([])
        let text = try await Self.readLosing(given) { _ in Self.words(Self.said(words, from: 10.5), end: 15, log: log) }
        #expect(text == "\(Self.before) \(Self.after) fim" && given.value.count == 4)
    }

    @Test(arguments: [(-0.6, -0.85, true), (-0.6, -0.95, false), (-0.1, -0.45, true)] as [(Float, Float, Bool)])
    func whereTheFirstReadingWasUnsureTheSecondOneMayBeToo(first: Float, second: Float, goesIn: Bool) async throws {
        let text = try await Self.readLosing(Locked([]), log: first) { _ in Self.words(Self.said(Self.lost, from: 10), end: 14, log: second) }
        #expect(text.contains(Self.lost) == goesIn)
    }

    @Test func aNumberInFiguresDoesNotComeAgainInWords() async throws {
        let text = try await Self.readLosing(Locked([]), first: "um dois três quatro cinco seis sete 36") { _ in
            Self.words(Self.said("trinta e seis", from: 10.5), end: 12)
        }
        #expect(text == "um dois três quatro cinco seis sete 36 \(Self.after) fim")
    }

    @Test func whenTheSecondEngineCannotBeOpenedOrFailsThePieceStaysAsItWas() async throws {
        for opens in [false, true] {
            let given = Locked<[[Float]]>([]), state = FakeNativeState(opensSecond: opens)
            let text = try await Self.readLosing(given, state: state) { _ in nil }
            #expect(text == "\(Self.before) \(Self.after) fim" && given.value.count == (opens ? 3 : 2) && state.secondLoads == 1)
        }
    }

    @Test func aPieceThatCameBackEmptyIsReadByTheSecondEngine() async throws {
        let state = FakeNativeState()
        let reading = try await Self.engine(Locked([]), state: state, answer: { _, _ in Self.words([], end: 0) }, second: { _, samples in
            Self.words([("tudo", 0), ("de-novo-palavra-por-palavra", 1)], end: Double(samples.count) / Double(Self.second))
        }).read(Self.voice(seconds: 70, pauses: [24, 47]))
        #expect(reading.text.hasPrefix("tudo de-novo") && reading.confidence.map { abs($0 - 0.9) < 1e-9 } == true)
        #expect(state.secondLoads == 1, "one for all the pieces")
    }

    @Test func theSecondEngineIsNotOpenedFromFilesThatFailTheCheck() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), checks = Locked(0), failures = Locked(0)
        let engine = Self.losing(given, state: state, verify: { checks.update { $0 += 1; return $0 == 1 } }, onLoadFailed: { failures.update { $0 += 1 } })
        #expect(try await engine.read(Self.speech()).text == "\(Self.before) \(Self.after) fim")
        #expect(checks.value == 2 && state.secondLoads == 0 && given.value.count == 2)
        #expect(failures.value == 0 && !engine.didFailToLoad && engine.isLoaded)
    }

    @Test func aRemovalThatBeginsWhileTheSecondEngineOpensClosesItBeforeTheFilesGo() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), folder = "fake-removal", failures = Locked(0)
        let opening = DispatchSemaphore(value: 0), engine = Self.losing(given, state: state, folder: folder, onLoadFailed: { failures.update { $0 += 1 } })
        #expect(await engine.waitUntilLoaded())
        state.whileOpeningSecond = { opening.wait() }
        let reading = Task { try await engine.read(Self.speech()).text }
        await pollWhile { state.secondLoads == 0 }
        let url = URL(fileURLWithPath: folder), key = WindowsParakeet.folderKey(url)
        let removal = Task { await WindowsParakeet.beginRemoval(of: url); return state.secondUnloads }
        // Nothing else opens from now on.
        await pollWhile {
            guard WindowsParakeet.enterLoad(key: key) else { return false }
            WindowsParakeet.leaveLoad(key: key)
            return true
        }
        opening.signal()
        #expect(await removal.value == 1)
        WindowsParakeet.endRemoval(of: url)
        #expect(try await reading.value == "\(Self.before) \(Self.after) fim")
        #expect(given.value.count == 2 && failures.value == 0 && !engine.didFailToLoad && state.secondUnloads == 1)
    }

    /// A load that fails after the removal began is part of that removal, not a damaged model.
    @Test(arguments: [true, false])
    func aRemovedModelDoesNotReportDamaged(duringVerification: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("removed-\(UUID().uuidString)", isDirectory: true)
        let key = WindowsParakeet.folderKey(folder), entered = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0)
        let failures = Locked(0), state = FakeNativeState()
        var hooks = state.hooks
        if !duringVerification {
            hooks.load = { _, _, _ in
                entered.signal()
                finish.wait()
                return nil
            }
        }
        // Named first: written inside the choice, the compiler cannot tell what it is.
        let failingCheck: @Sendable () -> Bool = {
            entered.signal()
            finish.wait()
            return false
        }
        let engine = WindowsParakeet(
            folder: folder, keepLoaded: { true }, verify: duringVerification ? failingCheck : nil,
            onLoadFailed: { failures.update { $0 += 1 } }, hooks: hooks
        )
        entered.wait()
        let removal = Task { await WindowsParakeet.beginRemoval(of: folder) }
        await pollWhile {
            guard WindowsParakeet.enterLoad(key: key) else { return false }
            WindowsParakeet.leaveLoad(key: key)
            return true
        }
        finish.signal()
        await removal.value
        WindowsParakeet.endRemoval(of: folder)
        #expect(!engine.didFailToLoad && failures.value == 0)
    }

    /// Both engines have the files of the model mapped, and Windows does not delete those. Closed between two pieces, they would
    /// take what was read with them.
    @Test func aRemovalWaitsForTheLongDictationAndForItsSecondEngine() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), folder = "fake-waits", url = URL(fileURLWithPath: folder)
        let session = Self.session(Self.losing(given, state: state, folder: folder)), audio = Self.speech(), key = WindowsParakeet.folderKey(url)
        try await Self.say(audio[..<(31 * Self.second)], to: session)
        try await Self.wait(session, said: 31 * Self.second) { given.value.count == 2 }
        let removal = Task { await WindowsParakeet.beginRemoval(of: url); return [state.unloads, state.secondUnloads] }
        await pollWhile {
            guard WindowsParakeet.enterLoad(key: key) else { return false }
            WindowsParakeet.leaveLoad(key: key)
            return true
        }
        try await Self.say(audio[(31 * Self.second)...], to: session)
        #expect(state.unloads == 0 && state.secondUnloads == 0)
        try await session.finishInput()
        #expect(await removal.value == [1, 1], "both closed before the files go")
        WindowsParakeet.endRemoval(of: url)
        #expect(try await Self.finals(session).map(\.text) == ["\(Self.before) \(Self.lost) \(Self.after) fim"])
        #expect(state.loads == 1 && state.secondLoads == 1)
    }

    /// A dictation left in the middle does not hold the removal.
    @Test func aRemovalDoesNotWaitForACancelledDictation() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), folder = "fake-left", url = URL(fileURLWithPath: folder)
        let session = Self.session(Self.losing(given, state: state, folder: folder))
        try await Self.say(Self.speech()[..<(31 * Self.second)], to: session)
        try await Self.wait(session, said: 31 * Self.second) { given.value.count == 2 }
        await session.cancel()
        await WindowsParakeet.beginRemoval(of: url)
        WindowsParakeet.endRemoval(of: url)
        #expect(state.unloads == 1 && state.secondUnloads == 1)
    }

    /// Nothing of it was read yet: no other text than all of it.
    @Test func whenTheModelIsRemovedBeforeTheFirstReadingTheOtherRecognizerTakesAllTheAudio() async throws {
        let given = Locked<[[Float]]>([]), folder = "fake-gone", url = URL(fileURLWithPath: folder)
        let provider = WindowsParakeetProvider(inference: Self.engine(given, folder: folder), reserve: Reserve(), livePartials: false)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        let said = Self.voice(seconds: 20).map { Int16($0 * 32_767) }
        try await session.append(Self.chunk(said))
        await WindowsParakeet.beginRemoval(of: url)
        defer { WindowsParakeet.endRemoval(of: url) }
        try await session.finishInput()
        #expect(given.value.isEmpty)
        #expect(try await Self.finals(session).map(\.text) == ["reserva \(said.count * 2)"])
    }

    @Test("a dictation cancelled while the second engine opens or reads closes it", arguments: [true, false])
    func cancelledWithTheSecondEngine(opening: Bool) async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), gate = DispatchSemaphore(value: 0), reads = Locked(0)
        let engine = Self.losing(given, state: state, whileSecondReads: {
            reads.update { $0 += 1 }
            if !opening { gate.wait() }
        })
        if opening { state.whileOpeningSecond = { gate.wait() } }
        let session = Self.session(engine)
        try await Self.say(Self.speech()[..<(31 * Self.second)], to: session)
        try await Self.wait(session, said: 31 * Self.second) { opening ? state.secondLoads == 1 : reads.value == 1 }
        await session.cancel()
        #expect(state.secondUnloads == 0)
        for _ in 0..<4 { gate.signal() }
        await waitWhile { state.secondUnloads == 0 }
        #expect(state.secondLoads == 1 && state.secondUnloads == 1)
        #expect(reads.value == (opening ? 0 : 1), "nobody waits for what it would read")
    }

    @Test func anErrorInTheLastReadingClosesTheSecondEngine() async throws {
        let state = FakeNativeState(), engine = Self.losing(Locked([]), state: state, lastFails: true)
        await #expect(throws: VersaillesError.self) { try await engine.read(Self.speech()) }
        await pollWhile { state.secondUnloads == 0 }
        #expect(state.secondLoads == 1 && state.secondUnloads == 1)
    }

    @Test func aDictationRightAfterAnotherHasASecondEngineOfItsOwn() async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), session = Self.session(Self.losing(given, state: state))
        for _ in 0..<2 {
            try await Self.say(Self.speech()[...], to: session)
            try await session.finishInput()
        }
        #expect(try await Self.finals(session).map(\.text) == Array(repeating: "\(Self.before) \(Self.lost) \(Self.after) fim", count: 2))
        await pollWhile { state.secondUnloads < 2 }
        #expect(state.secondLoads == 2 && state.secondUnloads == 2 && state.mostSecondsOpen == 1)
    }

    /// The engine for `speech`: every first piece leaves out 10–14, and the second engine has it.
    private static func losing(
        _ given: Locked<[[Float]]>, state: FakeNativeState, folder: String = "fake-long", lastFails: Bool = false,
        verify: (@Sendable () -> Bool)? = nil, onLoadFailed: (@Sendable () -> Void)? = nil, whileSecondReads: @escaping @Sendable () -> Void = {}
    ) -> WindowsParakeet {
        engine(given, state: state, folder: folder, answer: { _, samples in
            guard samples.count < 20 * second else { return words(said(before, from: 0) + said(after, from: 14), end: 18) }
            return lastFails ? nil : words([("fim", 0)], end: Double(samples.count) / Double(Self.second))
        }, second: { _, _ in
            whileSecondReads()
            return words(said(lost, from: 10), end: 14)
        }, verify: verify, onLoadFailed: onLoadFailed)
    }

    @Test(arguments: [true, false])
    func theSecondEngineGoesWithTheDictation(released: Bool) async throws {
        let given = Locked<[[Float]]>([]), state = FakeNativeState(), audio = Self.speech()
        let engine = Self.engine(given, state: state, answer: { reading, samples in
            reading == 0 ? Self.words(Self.said(Self.before, from: 0) + Self.said(Self.after, from: 14), end: 18)
                : Self.words([("fim", 0)], end: Double(samples.count) / Double(Self.second))
        }, second: { _, _ in Self.words(Self.said(Self.lost, from: 10), end: 14) })
        let session = Self.session(engine)
        try await Self.say(audio[..<(31 * Self.second)], to: session)
        try await Self.wait(session, said: 31 * Self.second) { given.value.count == 2 }
        #expect(state.secondLoads == 1 && state.secondUnloads == 0)
        if released {
            try await Self.say(audio[(31 * Self.second)...], to: session)
            try await session.finishInput()
            #expect(try await Self.finals(session).map(\.text) == ["\(Self.before) \(Self.lost) \(Self.after) fim"])
        } else {
            await session.cancel()
        }
        await pollWhile { state.secondUnloads == 0 }
        #expect(state.secondUnloads == 1 && state.unloads == 0 && engine.isLoaded)
    }

    private static func loudChunk(frames: Int, endNanos: UInt64) -> AudioChunk {
        let samples = (0..<frames).map { Int16(9_000 * sin(Double($0) * 2 * .pi * 220 / 16_000)) }
        return AudioChunk(format: format, data: samples.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: endNanos)
    }
}

/// The idle timer, in the test's hands: it runs out when the test says so, however busy the machine is.
private final class FakeIdleTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var armed: [UUID: CheckedContinuation<Void, Error>] = [:]

    var isWaiting: Bool { lock.withLock { !armed.isEmpty } }

    func sleep() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let cancelled = lock.withLock {
                    let cancelled = Task.isCancelled
                    if !cancelled { armed[id] = continuation }
                    return cancelled
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            lock.withLock { armed.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    func runOut() async {
        await pollWhile { !isWaiting }
        let waiting = lock.withLock {
            defer { armed = [:] }
            return Array(armed.values)
        }
        for continuation in waiting { continuation.resume() }
    }
}

private final class FakeNativeState: @unchecked Sendable {
    let timer = FakeIdleTimer()
    private let lock = NSLock()
    private var _loads = 0
    private var _unloads = 0
    private var _keep = false
    private var _secondLoads = 0
    private var _secondUnloads = 0
    private var _mostSecondsOpen = 0
    private var _whileOpeningSecond: @Sendable () -> Void = {}
    private let token = UnsafeMutableRawPointer(bitPattern: 0x1234)!
    let second = UnsafeMutableRawPointer(bitPattern: 0x5678)!
    let opensSecond: Bool

    init(opensSecond: Bool = true) { self.opensSecond = opensSecond }

    var secondLoads: Int { lock.withLock { _secondLoads } }
    var secondUnloads: Int { lock.withLock { _secondUnloads } }
    var mostSecondsOpen: Int { lock.withLock { _mostSecondsOpen } }
    var whileOpeningSecond: @Sendable () -> Void {
        get { lock.withLock { _whileOpeningSecond } }
        set { lock.withLock { _whileOpeningSecond = newValue } }
    }

    var loads: Int { lock.withLock { _loads } }
    var unloads: Int { lock.withLock { _unloads } }
    var keep: Bool {
        get { lock.withLock { _keep } }
        set { lock.withLock { _keep = newValue } }
    }

    var hooks: WindowsParakeet.Hooks {
        WindowsParakeet.Hooks(
            load: { [self] _, _, blankPenalty in
                guard blankPenalty == 0 else {
                    lock.withLock {
                        _secondLoads += 1
                        _mostSecondsOpen = max(_mostSecondsOpen, _secondLoads - _secondUnloads)
                    }
                    whileOpeningSecond()
                    return opensSecond ? second : nil
                }
                lock.withLock { _loads += 1 }
                return token
            },
            lastFault: { 0 },
            unload: { [self] handle in
                if handle == second { lock.withLock { _secondUnloads += 1 } } else if handle != nil { lock.withLock { _unloads += 1 } }
            },
            read: { _, samples, _ in
                WindowsParakeet.NativeResult(text: "olá", confidence: 0.9, wordMarks: [0, samples.count], wordMinLogProbs: [-0.01])
            },
            sleep: { [timer] _ in try await timer.sleep() }
        )
    }
}

private struct FakeTranscriber: ParakeetTranscribing {
    var reading = ParakeetReading(text: "")
    var shouldFail = false
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let result = try await read(samples)
        return (result.text, result.confidence)
    }
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        if shouldFail { throw VersaillesError.providerUnavailable("boom") }
        return reading
    }
}

private actor SampleCountTranscriber: ParakeetTranscribing {
    private(set) var counts: [Int] = []
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        counts.append(samples.count)
        return ("ok", 1.0)
    }
}

private actor CountingReserve: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "reserve")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Reserve"
    nonisolated let capabilities: Set<Capability> = [.speechToText]
    private(set) var sessions = 0
    func supportedLocales() async -> [String] { ["pt-BR", "ja-JP"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        sessions += 1
        return ReserveSession()
    }
}

private actor ReserveSession: SpeechToTextSession {
    private var bytes = 0
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
    func append(_ chunk: AudioChunk) { bytes += chunk.data.count }
    func finishInput() {
        pair.continuation.yield(Transcript(id: UUID(), text: "reserva \(bytes)", isFinal: true, locale: "pt-BR", confidence: nil,
                                           startedAt: Date(), updatedAt: Date(), providerID: "reserve"))
    }
    func cancel() { pair.continuation.finish() }
}

/// Answers with how many bytes it was given.
private struct Reserve: SpeechToTextProvider {
    let id = ProviderID(rawValue: "reserve")
    let kind = ProviderKind.speechToText
    let displayName = "Reserve"
    let capabilities: Set<Capability> = [.speechToText]
    func supportedLocales() async -> [String] { ["pt-BR", "ja-JP"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { Session() }

    private actor Session: SpeechToTextSession {
        private var bytes = 0
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        func append(_ chunk: AudioChunk) { bytes += chunk.data.count }
        func finishInput() {
            pair.continuation.yield(Transcript(id: UUID(), text: "reserva \(bytes)", isFinal: true, locale: "pt-BR", confidence: nil,
                                               startedAt: Date(), updatedAt: Date(), providerID: "reserve"))
        }
        func cancel() { pair.continuation.finish() }
    }
}
