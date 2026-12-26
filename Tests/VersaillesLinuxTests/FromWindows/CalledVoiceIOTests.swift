import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

/// A microphone that hears what the test says.
private final class Source: WindowsRequestVoice, @unchecked Sendable {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    private let lock = NSLock()
    private var isOpen = false
    var open: Bool { lock.withLock { isOpen } }
    /// What was asked of it.
    private(set) var asked: [String] = []
    /// What the person does just before it opens.
    var beforeItOpens: (@Sendable () async -> Void)?
    func setManualEndpointing(_ manual: Bool) async { lock.withLock { asked.append("manual \(manual)") } }
    func finishUtterance() async { lock.withLock { asked.append("finish") } }
    var isListeningNow: Bool { get async { open } }
    func startListening(locale: String, format: AudioFormat) async throws {
        await beforeItOpens?()
        lock.withLock { isOpen = true; asked.append("open") }
    }
    func stopListening() async { lock.withLock { isOpen = false } }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
    func say(_ text: String, final: Bool = true) {
        input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "openai-stt")))
    }
}

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

@Suite("Voice after pressing Falar")
struct CalledVoiceIOTests {
    /// To the extension: the words as they come, without what is secret in them, and why a short sentence did nothing.
    @Test(arguments: [false, true]) func theOpenMicrophoneSaysWhatItHearsAndWhyItWasSetAside(playing: Bool) async throws {
        let shell = FakeShell(), source = Source(), reads = Flag(false)
        let host = LinuxUIHost(shell: GnomeShell(bus: shell.way))
        defer { host.stop() }
        let window = LinuxOpenWindow(name: { "Versailles" }, sleep: { _ in while !reads.value { try await Task.sleep(for: .milliseconds(2)) } })
        let voice = CalledVoiceIO(source, soundPlaying: { playing }, isRequest: { _, _ in false }, names: { ["Versailles"] },
                                  hears: { window.hear($0) })
        func shown() throws -> [[String: Any]] {
            try shell.everythingAsked.filter { $0.method == "Microphone" }.map {
                try #require(JSONSerialization.jsonObject(with: Data($0.arguments.utf8)) as? [String: Any])
            }
        }
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        window.opened(for: 20, on: WindowsOverlay(host: host))
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("o cartão é 4111 1111 1111 1111", final: false)
        source.say("está ali")
        source.input.yield(.endpointReached)
        _ = await events.next()
        #expect(await events.next() == .endpointReached)
        try await eventually("the window, the words and the reason") { (try? shown().count) == 3 }
        let words = try #require(shown()[1]["words"] as? String)
        #expect(words.contains("cartão") && !words.contains("4111"))
        #expect(try shown()[2]["reason"] as? String == WakeSettingsText.setAside(playing ? .soundPlaying : .notARequest, name: "Versailles"))
        #expect(try shown().allSatisfy { $0["ofTheSession"] as? Bool == true })
        reads.value = true
        try await eventually("the reason leaves once it was read") { (try? shown().count) == 4 }
        #expect(try shown()[3]["reason"] == nil)
        // A sentence judged after the microphone closed brings nothing back.
        window.closed()
        window.hear(.setAside("está ali", .notARequest))
        host.overlayHide()
        await shell.wasAsked("Hide")
        #expect(try shown().count == 4)
        #expect(!shell.everythingAsked.contains { $0.arguments.contains("4111") })
    }

    /// The session opens a microphone for the answer to its question only when this one is closed.
    @Test func aRequestThatEndedWithTheShortcutLeavesNoMicrophoneOpen() async throws {
        let source = Source(), voice = CalledVoiceIO(source)
        var events = voice.events.makeAsyncIterator()
        try await voice.press(held: true) { try await voice.startListening(locale: "pt-BR", format: format) }
        // A breath in the middle: the shortcut is still held.
        source.input.yield(.endpointReached)
        _ = await events.next()
        #expect(voice.isListening)
        await voice.finishUtterance()
        await source.stopListening()
        source.say("clica em instalar")
        _ = await events.next()
        #expect(!voice.isListening, "before the session has the words")
        // The next press opens it again, and the end of the one before closes nothing of it.
        try await voice.press(held: true) { try await voice.startListening(locale: "pt-BR", format: format) }
        source.input.yield(.endpointReached)
        _ = await events.next()
        #expect(voice.isListening)
    }

    /// The name is not needed here, and may be written as a word that nobody knows.
    @Test(arguments: [
        ("Versais, quanto é doze vezes sete?", "quanto é doze vezes sete?"), ("Ver sais. Abre o navegador", "Abre o navegador"),
        ("Their sails, open the browser", "open the browser"), ("Amanhã, abre o navegador", nil), ("Rafael, abre o navegador", nil),
        ("Versais", nil), ("Versais.", nil), ("abre o navegador", nil), ("First, open the browser", nil),
    ] as [(String, String?)])
    func whatSoundsLikeTheNameIsNoPartOfTheRequest(said: String, request: String?) {
        #expect(CalledVoiceIO.withoutTheName(said, names: ["Versailles", "Oi Versailles"]) == request)
    }

    @Test("the sentence after the press is a request; later ones pass only when they are for the assistant")
    func marksAndFilters() async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, isRequest: { words, playing in words.hasPrefix("abre") && !playing })
        var events = voice.events.makeAsyncIterator()
        func next() async -> Transcript? {
            guard case let .transcript(heard)? = await events.next() else { return nil }
            return heard
        }
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say("o bloco de notas, abre e escreve um poema")
        #expect(await next()?.origin == .shortcut)

        // Talk with somebody else never reaches the session; the next request does.
        source.say("e depois disse que vinha jantar")
        source.say("abre o navegador")
        let request = await next()
        #expect(request?.text == "abre o navegador")
        #expect(request?.origin == .openMicrophone && request?.conversation == .silence)

        // A "sim" is only an answer while something is asked, and it keeps its own proof of who said it.
        source.say("sim")
        voice.setAsking(false)
        source.say("para")
        #expect(await next()?.text == "para")
        voice.setAsking(true)
        source.say("sim")
        let yes = await next()
        #expect(yes?.text == "sim" && yes?.conversation == nil && yes?.origin == .openMicrophone)

        // The session opened it for the answer to its own question: any words.
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("para a minha irmã Joana")
        #expect(await next()?.text == "para a minha irmã Joana")
    }

    @Test("over what the computer plays, words count as in silence only when somebody in the room said them",
          arguments: [MeasuredVoice.room, .silence, .partly, .loudspeaker, nil])
    func whoSaidIt(who: MeasuredVoice?) async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { words, playing in words == "para" || !playing }, measure: { _ in who })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        source.say("para")
        source.input.finish()
        guard case let .transcript(heard)? = await events.next() else { Issue.record("no transcript"); return }
        let isNear = who == .room || who == .silence
        #expect(heard.text == (isNear ? "abre o navegador" : "para"))
        guard isNear else { return }
        #expect(heard.measured == who && heard.conversation == (who == .room ? .playing : .silence) && heard.isJudgedRequest == (who == .room))
    }

    @Test("an order nobody can tell who gave passes when what it is about is here", arguments: [MeasuredVoice.partly, .mixed, .loudspeaker, nil])
    func whatIsHereMayTell(who: MeasuredVoice?) async throws {
        let source = Source()
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { words, playing in words != "e ele foi embora" && !playing },
                                  measure: { _ in who }, isItsTargetHere: { words, measured in words != "abre o cofre" && measured == who })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        for words in ["e ele foi embora", "abre o cofre", "abre o navegador"] { source.say(words) }
        source.input.finish()
        let heard = await events.next()
        guard who?.isInDoubt == true else { return #expect(heard == nil) }
        guard case let .transcript(order)? = heard else { Issue.record("no transcript"); return }
        #expect(order.text == "abre o navegador" && order.isJudgedRequest && order.conversation == .playing && order.measured == who)
    }

    @Test func aStopOnTheWayOfTheMicrophoneClosesItAsItOpens() async {
        let source = Source(), voice = CalledVoiceIO(source)
        source.beforeItOpens = { [unowned voice] in await voice.stopListening() }
        await #expect(throws: CancellationError.self) {
            try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        }
        #expect(!source.open && !voice.isOpen)
    }

    @Test("words heard while the person types do not reach the session")
    func typingWins() async throws {
        let source = Source(), typing = Flag(true)
        let voice = CalledVoiceIO(source, wordsCount: { !typing.value })
        var events = voice.events.makeAsyncIterator()
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        source.say("abre o navegador")
        source.input.yield(.endpointReached)
        guard case .endpointReached? = await events.next() else { Issue.record("the words passed"); return }
        typing.value = false
        source.say("abre o navegador")
        guard case .transcript? = await events.next() else { Issue.record("the words did not pass"); return }
    }

    @Test("words said while the computer plays sound are marked, even when it ends with them")
    func remembersSound() async throws {
        let source = Source(), playing = Flag(true)
        let voice = CalledVoiceIO(source, soundPlaying: { playing.value })
        var events = voice.events.makeAsyncIterator()
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.input.yield(.userSpeechStarted)
        _ = await events.next()
        playing.value = false
        source.say("aumenta o volume")
        guard case let .transcript(heard)? = await events.next() else { Issue.record("no transcript"); return }
        #expect(heard.conversation == .playing)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

@Suite("Microphone left open after a request")
struct OpenConversationTests {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    private func conversation(_ voice: CalledVoiceIO, _ log: Log, window: Duration? = .milliseconds(200)) -> OpenConversation {
        OpenConversation(
            voice: voice,
            session: .init(listen: {
                log.add("listen")
                try? await voice.startListening(locale: "pt-BR", format: format)
                return true
            }, close: {
                log.add("close")
                await voice.stopListening()
            }, rest: { if let listening = voice.listening { await voice.stopListening(listening) } }),
            window: { window }, volume: { if $0 { log.add("low") } }, pause: .milliseconds(10), reading: .milliseconds(10))
    }

    private func pressed() async throws -> (Source, CalledVoiceIO) {
        let source = Source(), voice = CalledVoiceIO(source)
        try await voice.press { try await voice.startListening(locale: "pt-BR", format: format) }
        return (source, voice)
    }

    @Test("it listens again after the request, without lowering the sound, and closes when nobody speaks")
    func listensAgainThenCloses() async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log)
        for state in [AgentState.listening, .thinking, .acting, .idle] { await open.handle(.stateChanged(state)) }
        for _ in 0..<300 where !(log.all.contains("listen") && source.open) { try await Task.sleep(for: .milliseconds(10)) }
        await open.handle(.stateChanged(.listening))
        #expect(log.all == ["low", "listen"] && source.open)
        for _ in 0..<300 where source.open || voice.isConversing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.all == ["low", "listen", "close"] && !source.open && !voice.isConversing)
    }

    @Test("stopped by the person, or with the window turned off, the microphone does not stay open",
          arguments: [true, false])
    func closesForGood(stopped: Bool) async throws {
        let (source, voice) = try await pressed()
        let log = Log(), open = conversation(voice, log, window: stopped ? .seconds(60) : nil)
        await open.handle(.stateChanged(.thinking))
        if stopped {
            await open.handle(.interrupted(.escapeKey))
            await open.handle(.stateChanged(.interrupted))
        }
        await open.handle(.stateChanged(.idle))
        for _ in 0..<300 where source.open { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!source.open)
        // Nor does it open again.
        try await Task.sleep(for: .milliseconds(200))
        #expect(log.all.isEmpty && !source.open)
    }

    @Test("a typed request opens no microphone")
    func typedStaysQuiet() async throws {
        let source = Source(), log = Log(), open = conversation(CalledVoiceIO(source), log)
        for state in [AgentState.thinking, .idle] { await open.handle(.stateChanged(state)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.all.isEmpty && !source.open)
    }
}
