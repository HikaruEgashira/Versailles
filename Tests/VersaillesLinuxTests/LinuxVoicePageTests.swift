import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// The Voice page says only what this system does.
@Suite struct LinuxVoicePageTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    private func assembly(_ bench: Bench) -> WindowsSessionAssembly {
        let assembly = WindowsSessionAssembly(overlay: FakeOverlay(), secrets: bench.secrets, transport: MockHTTPTransport(),
                                              configurationStore: bench.store, defaults: bench.defaults)
        assembly.voiceModels = bench.voice
        return assembly
    }

    @Test(arguments: ["pt-BR", "en-US"]) func itOffersNothingThatDoesNotWorkHere(_ language: String) async throws {
        let bench = try Bench(languages: [language]) { $0.microphone = { .granted } }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.take("wake.enabled\t1")
        let lines = await bench.settings.lines, ids = Set(lines.compactMap(\.id)), said = SettingsLine.encode(lines)
        #expect(ids.isDisjoint(with: ["wake.test", "sound.reduceNoise"]))
        #expect(ids.isSuperset(of: ["wake.enabled", "voice.micTest", "sound.lowers", "followUp.enabled"]))
        // Of the local mode, the words of the person and the memory.
        let (here, elsewhere) = language == "pt-BR"
            ? (["A voz pela internet também fica desligada.", "Só valem na voz pela internet.", "após 5 minutos"], ["escolhidas à parte", "Valem na voz deste computador", "60 segundos"])
            : (["Voice over the internet is off too.", "Only the voice over the internet uses them.", "after 5 minutes"], ["chosen separately", "Used by voice on this computer", "60 seconds"])
        for words in here { #expect(said.contains(words), "\(words)") }
        for words in elsewhere { #expect(!said.contains(words), "\(words)") }
    }

    @Test func theNameWithNoVoiceToHearItSaysWhatIsMissing() async throws {
        let bench = try Bench(), own = assembly(bench)
        defer { bench.end() }
        let page = try Bench { $0.wakeTest = { own.wakeTestSnapshot() } }
        defer { page.end() }
        let missing = SettingsLine.status(.bad, WakeSettingsText.unavailable(.speechModelNotInstalled, preferredLanguages: ["pt-BR"]))
        await page.settings.show(welcome: false)
        await page.take("wake.enabled\t1", "window.activated\t")
        #expect(await page.settings.lines.contains(missing))
        try bench.voice.pretendToHave(.parakeet)
        #expect(own.wakeTestSnapshot().unavailability == nil)
    }

    @Test(arguments: ["pt-BR", "en-US"]) func aComputerWithNoMicrophoneIsNotToldToAllowOne(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.status(.plain, language == "pt-BR" ? "Nenhum microfone encontrado" : "No microphone found")))
        #expect(await !bench.settings.lines.contains { if case let .row(_, detail, _, _) = $0 { detail.contains("permissões") || detail.contains("permissions") } else { false } })
    }

    @Test(arguments: ["0", "1"]) func theSilentModeIsTheSameWhenTheAppOpensAgain(_ silent: String) async throws {
        let bench = try Bench(saved: [.jev()])
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("replies.silent\t\(silent == "1" ? "0" : "1")", "replies.silent\t\(silent)")
        #expect(assembly(bench).silentMode == (silent == "1"))
    }

    @Test(.timeLimit(.minutes(1))) func theTestShowsHowLoudItIsUntilThePersonStopsIt() async throws {
        let bench = try Bench(), microphone = FakeAudioInput(chunks: [AudioChunk(format: Self.format, data: Data(repeating: 0x20, count: 3_200), hostTimeNanos: 1)], staysOpen: true)
        defer { bench.end() }
        let assembly = assembly(bench)
        let (levels, level) = AsyncStream<Int>.makeStream(), (ends, end) = AsyncStream<Bool>.makeStream()
        #expect(await assembly.beginMicrophoneTest(with: microphone, onLevel: { level.yield($0) }, onEnded: { end.yield($0) }) == .started)
        #expect(await levels.first { $0 > 0 } != nil)
        #expect(microphone.stopCount() == 0)
        await assembly.stopMicrophoneTest()
        #expect(microphone.stopCount() > 0)
        #expect(await ends.first { _ in true } == false, "it is over, and nothing went wrong")
        #expect(await levels.first { _ in true } == 0)
    }

    @Test func aMicrophoneThatDoesNotOpenIsSaid() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let assembly = assembly(bench)
        #expect(await assembly.beginMicrophoneTest(with: NoMicrophone(), onLevel: { _ in }, onEnded: { _ in Issue.record("it never began") }) == .failed)
        #expect(await assembly.beginMicrophoneTest(with: FakeAudioInput(staysOpen: true), onLevel: { _ in }, onEnded: { _ in }) == .started)
        await assembly.stopMicrophoneTest()
    }

    /// Its files are here, and are not what they say.
    @Test(.timeLimit(.minutes(1))) func aVoiceThatDoesNotLoadIsOfferedAgain() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try bench.voice.pretendToHave(.parakeet)
        let assembly = assembly(bench), engine = try #require(assembly.parakeetInUse())
        await #expect(throws: (any Error).self) { try await engine.read([0.1]) }
        while await bench.voice.damaged.isEmpty { await Task.yield() }
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.lines.contains(.status(.bad, "Não deu para carregar esta voz. Os arquivos podem estar estragados.")))
        #expect(await bench.settings.lines.contains { $0.id == "voice.get:parakeet-v3" })
    }
}

private final class NoMicrophone: AudioInput {
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { throw VersaillesError.providerUnavailable("no microphone") }
    func stop() async {}
}
