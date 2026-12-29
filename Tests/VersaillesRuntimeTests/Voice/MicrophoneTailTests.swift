import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
/// Of the first millisecond of the tests, on the clock of the audio.
private let origin: UInt64 = 9_000_000_000

private func moment(_ ms: Int) -> UInt64 { origin + UInt64(ms) * 1_000_000 }

/// The room from one millisecond to another. Every sample says when it was heard, so a seam cannot hide anything.
private func room(_ from: Int, _ to: Int) -> AudioChunk {
    let samples = (from * 16..<to * 16).map { Int16($0 % 30_000) }
    return AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: moment(to))
}

private func samples(_ chunks: [AudioChunk]) -> [Int] {
    chunks.flatMap { chunk in
        chunk.data.withUnsafeBytes { bytes in
            (0..<bytes.count / 2).map { Int(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }
}

private func all(_ from: Int, _ to: Int) -> [Int] { Array(from * 16..<to * 16) }

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + SignalWait.limit
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@Suite("Voice: from one microphone to the next")
struct MicrophoneTailTests {
    private let time = Box(moment(0))
    private let playing = Box<Bool?>(false)
    private let tail: MicrophoneTail

    init() {
        tail = MicrophoneTail(now: { [time] in time.value }, soundPlaying: { [playing] in playing.value })
        tail.keep(true)
    }

    /// The microphone of the name hears the room up to `ms`, 80 ms at a time.
    private func wake(from start: Int = 0, to ms: Int, isRead: Bool = true) {
        for from in stride(from: start, to: ms, by: 80) {
            _ = tail.take(room(from, from + 80), level: 0.1, from: .wake, keeps: true, isRead: isRead)
        }
    }

    private func request(_ from: Int, _ to: Int, keeps: Bool = false) -> [AudioChunk] {
        tail.take(room(from, to), level: 0.1, from: .request, keeps: keeps).map(\.chunk)
    }

    @Test func theNextStartsWhereTheOneBeforeWas() {
        wake(to: 800)
        tail.begin(at: moment(500))
        tail.opening(.request)
        let heard = request(770, 850) + request(850, 930)
        #expect(samples(heard) == all(500, 930), "every sample once, in order")
        #expect(heard.last?.hostTimeNanos == moment(930))
        for (one, next) in zip(heard, heard.dropFirst()) {
            let start = Double(next.hostTimeNanos) - Double(next.data.count / 2) / 16_000 * 1e9
            #expect(abs(start - Double(one.hostTimeNanos)) < 100_000, "the moments of the words stay right over the seam")
        }
    }

    @Test func theOneBeforeGoesOnUntilItReachesTheNext() async {
        wake(to: 800)
        tail.begin(at: moment(700))
        tail.opening(.request)
        let released = Box(false)
        let waiting = Task { [tail] in await tail.joined(); released.value = true }
        // Its first sound is of 840: up to there only the other one heard.
        #expect(request(840, 920).isEmpty)
        #expect(!released.value, "closing it now would lose what it is still hearing")
        wake(from: 800, to: 880, isRead: false)
        #expect(samples(request(920, 1_000)) == all(700, 1_000))
        await waiting.value
        #expect(released.value)
        wake(from: 880, to: 960, isRead: false)
        #expect(samples(request(1_000, 1_080)) == all(1_000, 1_080), "the one before is no longer listened to")
    }

    @Test func aHoleIsNotJoined() {
        wake(to: 800)
        tail.opening(.request)
        #expect(samples(request(1_000, 1_320)) == all(1_000, 1_320), "\"abre o\", and then \"Tube\", is another request")
    }

    @Test func aMicrophoneThatClosesGivesWhatItHeld() {
        wake(to: 800)
        tail.begin(at: moment(720))
        tail.opening(.request)
        #expect(request(860, 940).isEmpty)
        #expect(samples(tail.closed(.request).map(\.chunk)) == all(860, 940), "a key let go early keeps what was said")
    }

    @Test func aMicrophoneThatDoesNotOpenChangesNothing() async {
        wake(to: 400)
        tail.begin(at: moment(0))
        tail.opening(.request)
        tail.closed(.request)
        await tail.joined()
        wake(from: 400, to: 800)
        tail.opening(.request)
        #expect(samples(request(800, 880)) == all(0, 880))
    }

    @Test func thePressTakesTheMomentBeforeItAndNoMore() {
        wake(to: 1_600)
        time.value = moment(1_600)
        tail.beginAtThePress()
        tail.opening(.request)
        #expect(samples(request(1_600, 1_680)) == all(1_450, 1_680), "not the talk before the key went down")
    }

    @Test func whatWasReadAlreadyNeverComesBack() {
        _ = tail.take(room(0, 800), level: 0.1, from: .request, keeps: true)
        tail.begin(at: moment(600))
        tail.begin(at: moment(300))
        tail.opening(.wake)
        let heard = tail.take(room(720, 880), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(600, 880))
    }

    /// The words of a request are taken by whoever reads them: nothing of them is kept.
    @Test func aRequestIsNotKept() {
        tail.opening(.request)
        _ = request(0, 400)
        _ = request(400, 800)
        tail.opening(.wake)
        let heard = tail.take(room(780, 860), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(780, 860))
    }

    /// Said right after a request, on a busy computer: the window's microphone hears the next words while the first of them are
    /// still on their way from the request's.
    @Test func theWindowWaitsForWhatTheRequestsMicrophoneStillBrings() {
        func window(_ from: Int, _ to: Int) -> [Int] {
            samples(tail.take(room(from, to), level: 0.1, from: .wake, keeps: true).map(\.chunk))
        }
        tail.opening(.request)
        _ = request(0, 400)
        tail.opening(.wake)
        #expect(window(480, 560).isEmpty, "going on now would lose what the other one still brings")
        _ = tail.take(room(400, 480), level: 0.1, from: .request, keeps: true, isRead: false)
        #expect(window(560, 640) == all(400, 640))
    }

    /// The one before is late by more than any fixed wait, and goes on bringing sound: piece by piece, or all of it at once.
    @Test("it waits for a microphone that is behind, however far", arguments: [400, 1_040, 3_040], [true, false])
    func farBehind(late: Int, pieceByPiece: Bool) {
        func window(_ from: Int, _ to: Int) -> [Int] {
            samples(tail.take(room(from, to), level: 0.1, from: .wake, keeps: true).map(\.chunk))
        }
        func before(_ from: Int, _ to: Int) {
            _ = tail.take(room(from, to), level: 0.1, from: .request, keeps: true, isRead: false)
        }
        tail.opening(.request)
        // What it hears comes this much later.
        time.value = moment(400 + late)
        _ = request(0, 400)
        tail.opening(.wake)
        // The window opens now, with the last words of the room still on their way from the other one.
        let opens = 400 + late
        var heard: [Int] = [], brought = 400
        for from in stride(from: opens, to: opens + late + 240, by: 80) {
            time.value = moment(from + 80)
            if pieceByPiece { while brought + 80 + late <= from + 80, brought < opens + 80 { before(brought, brought + 80); brought += 80 } }
            else if from + 80 >= opens + late, brought == 400 { before(400, opens + 80); brought = opens + 80 }
            heard += window(from, from + 80)
        }
        #expect(heard == all(400, opens + late + 240).map { $0 % 30_000 }, "every sample once, in order")
    }

    /// Its own lateness is all it is waited for: one that died says nothing of it, and whoever speaks is not kept waiting.
    @Test("a microphone that brings nothing more is given up by its own lateness", arguments: [0, 1_000])
    func gone(late: Int) {
        tail.opening(.request)
        time.value = moment(400 + late)
        _ = request(0, 400)
        tail.opening(.wake)
        let opens = 480 + late
        var given: Int?
        for from in stride(from: opens, to: opens + 4_000, by: 80) where given == nil {
            time.value = moment(from + 80)
            if !tail.take(room(from, from + 80), level: 0.1, from: .wake, keeps: true).isEmpty { given = from + 80 - opens }
        }
        #expect(given == (300 + late + 79) / 80 * 80)
    }

    /// A reply is nobody's words, and with the name off nothing is kept: there is nothing to wait for.
    @Test("a microphone waits only for what it may be given", arguments: [true, false])
    func nothingToWaitFor(speaks: Bool) {
        wake(to: 400)
        if speaks { tail.assistantSpeaks(true) } else { tail.keep(false) }
        tail.opening(.request)
        #expect(samples(request(480, 560)) == all(480, 560))
    }

    @Test func theAssistantsVoiceIsNeverHandedOn() {
        _ = tail.take(room(0, 400), level: 0.1, from: .request, keeps: true)
        time.value = moment(400)
        tail.assistantSpeaks(true)
        #expect(tail.isHearingTheAssistant)
        _ = tail.take(room(400, 1_000), level: 0.3, from: .request, keeps: true)
        time.value = moment(1_000)
        tail.assistantSpeaks(false)
        #expect(tail.isHearingTheAssistant, "the loudspeaker still plays its last word")
        _ = tail.take(room(1_000, 1_600), level: 0.2, from: .request, keeps: true)
        tail.opening(.wake)
        let heard = tail.take(room(1_600, 1_680), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(1_400, 1_680), "0.4 s after the reply, and on")
        time.value = moment(1_400)
        #expect(!tail.isHearingTheAssistant)
    }

    @Test func itKeepsAFewSecondsAndForgetsAtTheEnd() {
        wake(to: 20_000)
        tail.begin(at: moment(0))
        tail.opening(.request)
        let kept = samples(request(20_000, 20_080)).count / 16
        #expect(kept <= 4_160 && kept >= 4_000)
        // The last microphone closed, with none on the way.
        tail.opening(.wake)
        wake(from: 20_080, to: 20_400)
        tail.closed(.wake)
        tail.opening(.request)
        #expect(samples(request(20_400, 20_480)).count == 80 * 16)
    }

    /// "Abre o Notas" runs, the app takes six seconds to come, and "não, o Safari" was said right away.
    @Test("the rest of a sentence outlives a slow opening, also with \"pare\" listened for", arguments: [true, false])
    func theRestIsKept(isKeptLonger: Bool) {
        wake(to: 800)
        tail.begin(at: moment(400))
        if isKeptLonger { tail.keepTheRest(since: moment(400)) }
        tail.opening(.request, toStop: true)
        for from in stride(from: 800, to: 6_400, by: 80) { _ = request(from, from + 80, keeps: true) }
        // The request is done, and its call given away again.
        tail.begin(at: moment(400))
        tail.opening(.wake)
        let heard = tail.take(room(6_400, 6_480), level: 0.1, from: .wake, keeps: true).map(\.chunk)
        #expect(samples(heard).count == (6_480 - (isKeptLonger ? 400 : 2_320)) * 16)
        // Only that once.
        wake(from: 6_480, to: 13_200)
        tail.opening(.request)
        #expect(samples(request(13_200, 13_280)).count < 5 * 16_000)
    }

    @Test func withTheNameOffNothingIsKept() {
        wake(to: 400)
        tail.keep(false)
        #expect(!tail.isKept)
        tail.opening(.request)
        #expect(samples(request(400, 480)).count == 80 * 16)
    }

    @Test("sound of this Mac while only the line listened", arguments: [(false, false), (true, true), (nil, true)] as [(Bool?, Bool)])
    func soundMeanwhile(reading: Bool?, mayHaveSounded: Bool) async {
        playing.value = reading
        #expect(tail.mayHaveSounded(since: moment(0)), "nobody read it yet")
        _ = tail.take(room(0, 80), level: 0.1, from: .request, keeps: true)
        #expect(await eventually { tail.mayHaveSounded(since: moment(0)) == mayHaveSounded })
        #expect(tail.mayHaveSounded(since: moment(500)), "nothing was read since")
    }

    /// Read out while the microphone of its answer gets ready.
    @Test func aQuestionReadOutIsNotHandedToWhoWaitsForItsAnswer() {
        tail.assistantSpeaks(true)
        tail.opening(.request)
        _ = tail.take(room(0, 400), level: 0.1, from: .request, keeps: true, isRead: false)
        time.value = moment(400)
        tail.assistantSpeaks(false)
        _ = tail.take(room(400, 840), level: 0.1, from: .request, keeps: true, isRead: false)
        tail.opening(.request)
        #expect(samples(request(840, 920)) == all(800, 920), "nor its echo")
    }

    /// The recognizer of the answer was slow: the key came up before anybody listened.
    @Test func whatIsSaidAfterTheReleaseIsNotSaidWithTheKey() {
        for from in stride(from: 0, to: 2_000, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .request, keeps: true) }
        time.value = moment(1_000)
        tail.beginAtThePress()
        time.value = moment(1_500)
        tail.endAtTheRelease()
        tail.opening(.request)
        #expect(samples(request(2_000, 2_080)) == all(850, 1_750), "with the end of the last word")
        // Ready in time: whoever listens stops by itself, and nothing is left for the next one.
        tail.endAtTheRelease()
        tail.opening(.wake)
        #expect(samples(tail.take(room(2_080, 2_160), level: 0.1, from: .wake, keeps: true).map(\.chunk)) == all(2_080, 2_160).map { $0 % 30_000 })
    }

    /// A Bluetooth headset: what was said at the release comes out of it 0.2 s later.
    @Test func whatALateMicrophoneStillBringsAtTheReleaseWasSaidWithTheKey() {
        let time = time, tail = MicrophoneTail(now: { time.value }, latency: { .milliseconds(200) })
        tail.keep(true)
        time.value = moment(1_000)
        tail.beginAtThePress()
        #expect(tail.releasedAt == nil)
        tail.opening(.request)
        _ = tail.take(room(1_000, 1_400), level: 0.1, from: .request, keeps: true, isRead: false)
        time.value = moment(1_400)
        tail.endAtTheRelease()
        #expect(tail.releasedAt == moment(1_400))
        tail.opening(.request)
        let heard = tail.take(room(1_400, 2_400), level: 0.1, from: .request, keeps: false).map(\.chunk)
        #expect(samples(heard) == all(1_000, 1_850), "0.2 s on the way and 0.25 s more")
        #expect(SharedMicrophone(LateMicrophone(), tail: tail).requests.latency == .milliseconds(200))
    }

    /// A video of half a second, between two of the readings made in a quiet room.
    @Test func aShortSoundIsNoticedByWhatTheMicrophoneHears() async {
        _ = tail.take(room(0, 80), level: 0, from: .request, keeps: true)
        #expect(await eventually { !tail.mayHaveSounded(since: moment(0)) })
        playing.value = true
        for from in stride(from: 240, to: 720, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .request, keeps: true) }
        #expect(await eventually { tail.mayHaveSounded(since: moment(0)) }, "words said over it were not said in silence")
        playing.value = false
    }

    @Test func aReplyIsAnnouncedByTheLoudspeakers() async throws {
        let speakers = AssistantSpeakers(FakeAudioOutput(), tail: tail)
        #expect(!tail.isHearingTheAssistant)
        try await speakers.play(AsyncThrowingStream { $0.finish() })
        #expect(tail.isHearingTheAssistant)
        time.value = moment(400)
        #expect(!tail.isHearingTheAssistant)
    }
}

/// A microphone the test speaks into, counting how often it was opened.
private final class CountedMicrophone: AudioInput, @unchecked Sendable {
    let log = Box<[String]>([])
    let fails = Box(false)
    /// While it closes.
    let closes = Box<(@Sendable () async -> Void)?>(nil)
    private let output = Box<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(nil)

    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        if fails.value { throw VersaillesError.providerUnavailable("no device") }
        let (stream, output) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        self.output.value = output
        log.update { $0.append("open") }
        return stream
    }
    func stop() async {
        let open = output.value
        output.value = nil
        guard let open else { return }
        await closes.value?()
        open.finish()
        log.update { $0.append("close") }
    }
    func hear(_ from: Int, _ to: Int) { _ = output.value?.yield(room(from, to)) }
    var opens: [String] { log.value }
}

/// Whoever listens, and what reached them.
private final class Ear: @unchecked Sendable {
    private let chunks = Box<[AudioChunk]>([])
    private let over = Box(false)
    init(_ stream: AsyncThrowingStream<AudioChunk, Error>) {
        Task { [chunks, over] in
            do { for try await chunk in stream { chunks.update { $0.append(chunk) } } } catch {}
            over.value = true
        }
    }
    var heard: [Int] { samples(chunks.value) }
    var isOver: Bool { over.value }
}

@Suite("Voice: one microphone, and who listens to it")
struct SharedMicrophoneTests {
    private let device = CountedMicrophone()
    private let tail = MicrophoneTail(now: { moment(0) })
    private let limits = AsyncStream<Void>.makeStream()
    private let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)

    /// The time it waits for who listens next is over when the test says so (`limits`), never because the machine is slow.
    private func shared(_ tail: MicrophoneTail? = nil, mayOpen: Bool = true) -> SharedMicrophone {
        SharedMicrophone(device, tail: tail ?? self.tail, mayOpen: { mayOpen }, sleep: { [stream = limits.stream] _ in
            for await _ in stream { return }
            throw CancellationError()
        })
    }

    @Test func theAnswerHeldGoesOnWithTheSameMicrophone() async throws {
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { stop.heard == all(0, 80) })
        await shared.commands.stop(leavingItFor: .heldAnswer)
        #expect(await eventually { stop.isOver })
        device.hear(80, 160)
        let answer = Ear(try await shared.requests.start(configuration))
        device.hear(160, 240)
        #expect(await eventually { answer.heard == all(80, 240) }, "also what was said while nobody was ready")
        #expect(device.opens == ["open"])
        await shared.commands.stop()
        device.hear(240, 320)
        #expect(await eventually { answer.heard == all(80, 320) }, "the one who left cannot close it")
        await shared.requests.stop()
        #expect(device.opens == ["open", "close"])
        #expect(await eventually { answer.isOver })
    }

    /// Audio goes on arriving, on its own thread, while who listens changes.
    @Test func nothingIsLostWhileWhoListensChanges() async throws {
        for _ in 0..<40 {
            let device = CountedMicrophone(), tail = MicrophoneTail(now: { moment(0) })
            let shared = SharedMicrophone(device, tail: tail)
            await shared.openAhead(configuration)
            let speaking = Task.detached {
                for piece in 0..<60 {
                    device.hear(piece * 10, piece * 10 + 10)
                    if piece.isMultiple(of: 6) { await Task.yield() }
                }
            }
            let request = Ear(try await shared.requests.start(configuration))
            await speaking.value
            await shared.requests.stop()
            #expect(await eventually { request.isOver })
            #expect(request.heard == all(0, 600))
        }
    }

    /// The time it is left open for the window is over, and what it heard is still on its way.
    @Test func itStaysOpenWhileTheNextOneWaitsForItsSound() async throws {
        tail.keep(true)
        let waits = Box(0)
        let shared = SharedMicrophone(device, tail: tail, sleep: { [stream = limits.stream] _ in
            waits.update { $0 += 1 }
            for await _ in stream { return }
            throw CancellationError()
        })
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { request.heard == all(0, 80) })
        await shared.requests.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        #expect(tail.take(room(480, 560), level: 0.1, from: .wake, keeps: true).isEmpty)
        limits.continuation.yield()
        #expect(await eventually { waits.value == 2 || device.opens.count == 2 })
        #expect(device.opens == ["open"], "what was said in between is still to come")
        device.hear(80, 480)
        #expect(await eventually { !tail.waits(for: .request) })
        let heard = samples(tail.take(room(560, 640), level: 0.1, from: .wake, keeps: true).map(\.chunk))
        #expect(heard == all(80, 640))
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] }, "then nobody needs it")
    }

    /// The shortcut goes down while the next one still waits for the sound of this microphone: each of the two needs it open.
    @Test func withTheShortcutDownTooTheSoundOfTheNextOneIsLookedAtFirst() async throws {
        tail.keep(true)
        let waits = Box<[Duration]>([]), handover = SharedMicrophone.HandoverLimits().handover, ahead = SharedMicrophone.HandoverLimits().ahead
        let shared = SharedMicrophone(device, tail: tail, sleep: { [stream = limits.stream] limit in
            waits.update { $0.append(limit) }
            for await _ in stream { return }
            throw CancellationError()
        })
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { request.heard == all(0, 80) })
        await shared.requests.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        #expect(tail.take(room(480, 560), level: 0.1, from: .wake, keeps: true).isEmpty)
        shared.holdBegins()
        #expect(tail.waits(for: .request))
        limits.continuation.yield()
        #expect(await eventually { waits.value.count == 2 || device.opens.count == 2 })
        #expect(waits.value == [handover, handover], "looked at again soon: the wait of the shortcut is much longer")
        device.hear(80, 480)
        #expect(await eventually { !tail.waits(for: .request) })
        limits.continuation.yield()
        #expect(await eventually { waits.value.count == 3 || device.opens.count == 2 })
        #expect(waits.value.last == ahead, "then only the shortcut needs it")
        #expect(device.opens == ["open"])
        shared.dropTheHold()
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
    }

    /// Both went silent: nothing will ever say that the sound arrived.
    @Test func itIsNotLeftOpenForASoundThatNeverComes() async throws {
        tail.keep(true)
        let waited = Box(Duration.zero)
        let shared = SharedMicrophone(device, tail: tail, sleep: { limit in waited.update { $0 += limit } })
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { request.heard == all(0, 80) })
        tail.opening(.wake)
        #expect(tail.take(room(480, 560), level: 0.1, from: .wake, keeps: true).isEmpty)
        await shared.requests.stop(leavingItFor: .nextRequest)
        #expect(await eventually { device.opens == ["open", "close"] })
        #expect((.seconds(5)...(.seconds(6))).contains(waited.value), "closed at once, there was nothing to wait for: \(waited.value)")
    }

    @Test func anotherKindOfMicrophoneOpensAnew() async throws {
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        await shared.commands.stop(leavingItFor: .heldAnswer)
        _ = Ear(try await shared.requests.start(AudioInputConfiguration(format: format, voiceProcessing: true)))
        #expect(device.opens == ["open", "close", "open"])
        await shared.requests.stop()
    }

    @Test func forTheWindowItClosesOnceTheOtherFollows() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard.count == 400 * 16 })
        await shared.commands.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        device.hear(400, 480)
        #expect(await eventually { samples(tail.take(room(460, 470), level: 0.1, from: .wake, keeps: true).map(\.chunk)).isEmpty == false })
        #expect(device.opens == ["open"])
        device.hear(480, 560)
        #expect(await eventually { device.opens == ["open", "close"] }, "never two for longer than the change takes")
    }

    @Test func nobodyComesAndItCloses() async throws {
        tail.keep(true)
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        await shared.commands.stop(leavingItFor: .nextRequest)
        #expect(device.opens == ["open"])
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
    }

    @Test("with no window to come, or a reply playing, it closes at once", arguments: [true, false])
    func noWindow(speaks: Bool) async throws {
        tail.keep(speaks)
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        if speaks { tail.assistantSpeaks(true) }
        await shared.commands.stop(leavingItFor: .nextRequest)
        #expect(device.opens == ["open", "close"])
    }

    @Test func openedAheadNothingIsLostWhileTheRecognizerGetsReady() async throws {
        let shared = shared()
        await shared.openAhead(configuration)
        device.hear(0, 80)
        device.hear(80, 160)
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(160, 240)
        #expect(await eventually { request.heard == all(0, 240) })
        #expect(device.opens == ["open"])
        await shared.closeIfUnused()
        await shared.closeOrphan()
        #expect(device.opens == ["open", "close"], "an orphan closes, whoever listens; one in use is not unused")
    }

    /// The shortcut pressed again at once: the bar and the keys both open it, with the one before still closing.
    @Test func openedByTwoWhileTheOneBeforeClosesItOpensOnce() async throws {
        let shared = shared(), (closed, close) = AsyncStream<Void>.makeStream(), isClosing = Box(false)
        device.closes.value = {
            isClosing.value = true
            for await _ in closed { return }
        }
        await shared.openAhead(configuration)
        let closing = Task { await shared.closeIfUnused() }
        #expect(await eventually { isClosing.value })
        let request = Task { Ear(try await shared.requests.start(configuration)) }
        try await Task.sleep(for: .milliseconds(20))
        let ahead = Task { await shared.openAhead(configuration) }
        try await Task.sleep(for: .milliseconds(20))
        close.finish()
        await closing.value
        await ahead.value
        let ear = try await request.value
        device.hear(0, 80)
        #expect(await eventually { ear.heard == all(0, 80) })
        #expect(device.opens == ["open", "close", "open"])
    }

    /// Nearly 3 s while the pill and the recognizer get ready, from a microphone that brings 10 ms at a time.
    @Test func aLongWaitLosesNoneOfTheStart() async throws {
        let readings = Box(0)
        let tail = MicrophoneTail(now: { moment(0) }, soundPlaying: { readings.update { $0 += 1 }; return false })
        let shared = SharedMicrophone(device, tail: tail, sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        await shared.openAhead(configuration)
        for piece in 0..<290 { device.hear(piece * 10, piece * 10 + 10) }
        // With something heard, five readings for each second of audio.
        #expect(await eventually { readings.value == 15 })
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(2_900, 2_910)
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 2_910).map { $0 % 30_000 })
    }

    /// A slow computer, or a keyring that takes its time: who pressed is still waiting for who listens, and what they said is only here.
    @Test("what was said with a press is kept for who is slow to listen, held or let go", arguments: [true, false])
    func aSlowListenerLosesNothingSaidWithThePress(released: Bool) async throws {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), waits = Box(0)
        let shared = SharedMicrophone(device, tail: tail, sleep: { [stream = limits.stream] _ in
            waits.update { $0 += 1 }
            for await _ in stream { return }
            throw CancellationError()
        })
        tail.beginAtThePress(at: moment(200))
        await shared.openAhead(configuration)
        device.hear(200, 280)
        now.value = moment(3_200)
        limits.continuation.yield()
        #expect(await eventually { waits.value == 2 }, "it waits again")
        #expect(device.opens == ["open"])
        device.hear(280, 1_000)
        if released { tail.endAtTheRelease(at: moment(1_000)) }
        device.hear(1_000, 1_250)
        // Let go, the room goes on for longer than what is kept, and it pushes out nothing that was said.
        let until = released ? 12_000 : 6_000
        for from in stride(from: 1_250, to: until, by: 250) { device.hear(from, from + 250) }
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(until, until + 80)
        let said = (released ? all(200, 1_250) : all(200, until + 80)).map { $0 % 30_000 }
        #expect(await eventually { request.heard.count >= said.count })
        #expect(request.heard == said)
        #expect(device.opens == ["open"])
        await shared.requests.stop()
    }

    /// The keys may be told late, or a busy computer gets to them late: the wait counts from when the app was told.
    @Test func aPressToldLateIsWaitedForAsLong() async {
        let now = Box(moment(20_000)), tail = MicrophoneTail(now: { now.value }), waits = Box(0)
        let shared = SharedMicrophone(device, tail: tail, sleep: { [stream = limits.stream] _ in
            waits.update { $0 += 1 }
            for await _ in stream { return }
            throw CancellationError()
        })
        tail.beginAtThePress(at: moment(200))
        await shared.openAhead(configuration)
        now.value = moment(23_100)
        limits.continuation.yield()
        #expect(await eventually { waits.value == 2 }, "it waits again")
        #expect(device.opens == ["open"])
        now.value = moment(28_100)
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
    }

    @Test func aPressNobodyComesForStillClosesTheMicrophone() async {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), shared = shared(tail)
        tail.beginAtThePress(at: moment(200))
        await shared.openAhead(configuration)
        now.value = moment(8_100)
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
    }

    @Test func aTapClosesWhatWasOpenedAhead() async {
        let shared = shared()
        await shared.openAhead(configuration)
        await shared.closeIfUnused()
        #expect(device.opens == ["open", "close"])
    }

    @Test func calledOffBeforeItsTurnItDoesNotOpen() async {
        let shared = shared()
        let ahead = Task {
            try? await Task.sleep(for: .seconds(60))
            await shared.openAhead(configuration)
        }
        ahead.cancel()
        await ahead.value
        #expect(device.opens.isEmpty)
    }

    @Test func withoutPermissionNothingOpensAhead() async {
        await shared(mayOpen: false).openAhead(configuration)
        #expect(device.opens.isEmpty)
    }

    @Test func whyItDoesNotOpenIsSaidToWhoListens() async {
        device.fails.value = true
        let shared = shared()
        await shared.openAhead(configuration)
        await #expect(throws: VersaillesError.self) { try await shared.requests.start(configuration) }
    }

    @Test func anotherWhoCannotOpenItRepeatsNothing() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard == all(0, 400) })
        device.fails.value = true
        await #expect(throws: VersaillesError.self) { try await shared.requests.start(configuration) }
        device.hear(400, 480)
        #expect(await eventually { stop.heard.count >= 480 * 16 })
        #expect(stop.heard == all(0, 480))
        await shared.commands.stop()
    }

    /// "Confirmar" said before the question was on the screen is no answer to it.
    @Test func commandsHearOnlyTheirOwnMicrophone() async throws {
        tail.keep(true)
        _ = tail.take(room(0, 80), level: 0.1, from: .wake, keeps: true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(80, 160)
        #expect(await eventually { stop.heard == all(80, 160) })
        await shared.commands.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        let next = tail.take(room(150, 230), level: 0.1, from: .wake, keeps: true)
        #expect(samples(next.map(\.chunk)) == all(0, 230), "and the next request has it all")
        limits.continuation.yield()
    }

    /// "Pare" is cut by nothing of the microphone before, and waits for none of it.
    @Test("the microphone of \"pare\" gives all it hears, at once", arguments: [100, 200])
    func pareIsWholeAndAtOnce(opens: Int) async throws {
        tail.keep(true)
        _ = tail.take(room(0, 80), level: 0.1, from: .wake, keeps: true)
        _ = tail.take(room(80, 160), level: 0.1, from: .wake, keeps: true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(opens, opens + 80)
        #expect(await eventually { !stop.heard.isEmpty })
        #expect(stop.heard == all(opens, opens + 80))
        await shared.commands.stop()
    }

    /// Stopped with Esc or "pare": what was being said does not come back as a request.
    @Test func aRequestStoppedLeavesNothingForTheWindow() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard == all(0, 400) })
        await shared.commands.stop()
        #expect(await eventually { stop.isOver })
        tail.opening(.wake)
        #expect(samples(tail.take(room(420, 500), level: 0.1, from: .wake, keeps: true).map(\.chunk)) == all(420, 500))
    }

    @Test func theNextQuestionHearsNothingSaidToTheOneBefore() async throws {
        let shared = shared()
        for from in [0, 1_000] {
            await shared.commands.openAhead(configuration)
            device.hear(from, from + 80)
            let answer = Ear(try await shared.commands.start(configuration))
            device.hear(from + 80, from + 400)
            #expect(await eventually { answer.heard == all(from, from + 400) })
            await shared.commands.stop()
            #expect(await eventually { answer.isOver })
        }
        #expect(device.opens == ["open", "close", "open", "close"])
    }

    // MARK: "Pare" and the answers

    @Test("what was said while a question waited is nobody's next request, however it ended", arguments: ["confirmar", "cancelar", "sim"])
    func afterAQuestion(words: String) async throws {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), shared = shared(tail)
        tail.keep(true)
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source,
                                        onCommand: { tail.begin() })
        _ = await listener.open(locale: "pt-BR", during: .request)
        await listener.expectAnswer(ExpectedAnswer())
        device.hear(0, 400)
        // Clicked, or out of time, before the word was over.
        try #require(await recognizer.sessions.first).say(words)
        #expect(await eventually { await listener.weighedForTesting == 1 })
        now.value = moment(400)
        await listener.expectAnswer(nil)
        device.hear(400, 480)
        await listener.close(leavingItFor: .nextRequest)
        let next = Ear(try await shared.requests.start(configuration))
        device.hear(480, 560)
        // The whole of it, not only its last sample: the tail's piece can land after the new sound's.
        #expect(await eventually { next.heard == all(400, 560) })
        await shared.requests.stop()
    }

    /// On a busy computer, the sound of the answer still on its way when the next one takes the microphone.
    @Test func whatWasSaidToAQuestionIsNobodysHoweverLateItComes() async throws {
        tail.keep(true)
        let shared = shared()
        _ = try await shared.commands.startToStop(configuration)
        tail.begin(at: moment(400))
        await shared.commands.stop(leavingItFor: .nextRequest)
        let next = Ear(try await shared.requests.start(configuration))
        for from in stride(from: 0, to: 560, by: 80) { device.hear(from, from + 80) }
        #expect(await eventually { next.heard.last == all(0, 560).last })
        #expect(next.heard == all(400, 560))
        await shared.requests.stop()
    }

    @Test("a command is nobody's next request, and what follows it is", arguments: [("pt-BR", "pare"), ("en-US", "stop")])
    func afterACommand(locale: String, words: String) async throws {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), shared = shared(tail)
        tail.keep(true)
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source,
                                        onCommand: { tail.begin() })
        let commands = await listener.open(locale: locale)
        device.hear(0, 400)
        now.value = moment(400)
        try #require(await recognizer.sessions.first).say(words)
        for await command in commands {
            #expect(command == .stop)
            break
        }
        device.hear(400, 480)
        #expect(await eventually { tail.goesOn(with: .request) })
        await listener.close(leavingItFor: .nextRequest)
        #expect(device.opens == ["open"], "until the next one listens")
        device.hear(480, 560)
        let next = Ear(try await shared.requests.start(configuration))
        device.hear(560, 640)
        #expect(await eventually { next.heard == all(400, 640) })
        await shared.requests.stop()
        #expect(device.opens == ["open", "close"])
    }

    @Test func aQuestionOpensItsMicrophoneBesideTheRecognizer() async throws {
        let shared = shared(), latch = LoopLatch(), recognizer = ScriptedOnDeviceRecognizer(slowAfterFirst: latch)
        _ = try await recognizer.makeSession(locale: "pt-BR", format: format)
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source)
        let opening = Task { await listener.open(locale: "pt-BR", during: .question) }
        #expect(await eventually { device.opens == ["open"] }, "the recognizer is not ready yet")
        await latch.open()
        _ = await opening.value
        #expect(await listener.isListening)
        await listener.close()
        #expect(device.opens == ["open", "close"])
    }

    @Test func aQuestionWithoutARecognizerLeavesNothingOpen() async {
        let listener = StopOnlyListener(audioInput: shared().commands, recognizer: ScriptedOnDeviceRecognizer(fails: true),
                                        clock: ManualTimeSource().source)
        _ = await listener.open(locale: "en-US", during: .question)
        #expect(await !listener.isListening)
        #expect(device.opens == device.opens.filter { $0 == "open" }.flatMap { [$0, "close"] })
        await listener.close()
    }
}

private struct LateMicrophone: AudioInput {
    let latency = Duration.milliseconds(200)
    let level = AsyncStream<Float> { _ in }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { AsyncThrowingStream { _ in } }
    func stop() async {}
}

/// The shortcut goes down while the request before still ends: whoever listens to it comes much later than usual.
@Suite("Voice: what is said with the shortcut held waits for its turn")
struct HeldSpeechTests {
    private let device = CountedMicrophone()
    private let time = Box(moment(0))
    private let tail: MicrophoneTail
    private let limits = AsyncStream<Void>.makeStream()
    private let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)
    private let shared: SharedMicrophone

    init() {
        tail = MicrophoneTail(now: { [time] in time.value })
        shared = SharedMicrophone(device, tail: tail, sleep: { [stream = limits.stream] _ in
            for await _ in stream { return }
            throw CancellationError()
        })
    }

    private func press(at ms: Int, follows: Bool = false) async {
        tail.beginAtThePress(at: moment(ms))
        shared.holdBegins(follows: follows)
        await shared.openAhead(configuration)
    }

    private func release(at ms: Int) {
        tail.endAtTheRelease(at: moment(ms))
        shared.holdEnds()
    }

    private func speak(_ from: Int, _ to: Int) {
        for piece in stride(from: from, to: to, by: 10) { device.hear(piece, piece + 10) }
    }

    /// Each piece got to where it is kept, or was heard by who listens.
    private func isKept(until ms: Int) async -> Bool { await eventually { shared.heldUntil.map { $0 >= moment(ms) } == true } }

    private func listenInTurn() async throws -> Ear {
        shared.theHoldIsNext()
        return Ear(try await shared.requests.start(configuration))
    }

    @Test("all of it is there, however long the one before takes", arguments: [1_000, 6_000, 40_000])
    func waits(ms: Int) async throws {
        await press(at: 0)
        speak(0, ms)
        #expect(await isKept(until: ms))
        limits.continuation.yield()
        shared.theHoldIsNext()
        #expect(!shared.theHoldIsOver, "the person still talks, and is listened to")
        let request = try await listenInTurn()
        speak(ms, ms + 100)
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, ms + 100).map { $0 % 30_000 })
        #expect(device.opens == ["open", "close"], "the microphone stays open with the shortcut down")
    }

    /// The end of a reply empties the line of the microphones, and so does what another request takes.
    @Test func whatTheOthersTakeIsNotTakenFromIt() async throws {
        await press(at: 0)
        tail.assistantSpeaks(true)
        speak(0, 500)
        #expect(await isKept(until: 500))
        time.value = moment(500)
        tail.assistantSpeaks(false)
        tail.begin(at: moment(500))
        let pare = Ear(try await shared.commands.start(configuration))
        speak(500, 900)
        #expect(await isKept(until: 900))
        await shared.commands.stop(leavingItFor: .nextRequest)
        speak(900, 1_200)
        #expect(await isKept(until: 1_200))
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver && pare.isOver })
        #expect(request.heard == all(0, 1_200))
        #expect(device.opens == ["open", "close"])
    }

    /// "Ativar escuta" listens already, or hears the reply being read, until the session changes over to the shortcut.
    @Test func whatTheOpenConversationHearsAfterThePressIsKeptToo() async throws {
        let conversation = Ear(try await shared.requests.start(configuration))
        speak(0, 400)
        #expect(await eventually { conversation.heard == all(0, 400) })
        await press(at: 400)
        speak(400, 700)
        #expect(await isKept(until: 700))
        await shared.requests.stop()
        #expect(await eventually { conversation.isOver })
        speak(700, 900)
        #expect(await isKept(until: 900))
        let request = try await listenInTurn()
        speak(900, 1_000)
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(400, 1_000))
        #expect(device.opens == ["open", "close"])
    }

    /// Let go before its turn: the microphone closes, and what comes later opens none to hand it over.
    @Test func letGoItWaitsWithTheMicrophoneClosed() async throws {
        await press(at: 0)
        speak(0, 2_000)
        #expect(await isKept(until: 2_000))
        release(at: 1_500)
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
        #expect(!shared.theHoldIsOver, "nobody is there for it yet")
        shared.theHoldIsNext()
        #expect(shared.theHoldIsOver, "and the pill does not say that it listens")
        let request = try await listenInTurn()
        #expect(!shared.theHoldIsOver)
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 1_750), "250 ms more, for the last syllable")
        #expect(device.opens == ["open", "close"])
    }

    /// The question of the request before opens a microphone of its own. What was said before it is no answer.
    @Test func nobodyElseIsGivenIt() async throws {
        await press(at: 0)
        speak(0, 300)
        #expect(await isKept(until: 300))
        release(at: 200)
        // Its last sound never comes, and nobody waits for it for ever.
        limits.continuation.yield()
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
        // Another request came first, and it asks something.
        shared.theHoldIsNext()
        shared.theHoldIsNext(false)
        let answer = Ear(try await shared.requests.start(configuration))
        speak(1_000, 1_100)
        #expect(await eventually { answer.heard == all(1_000, 1_100) })
        await shared.requests.stop()
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 300))
    }

    /// The same with the shortcut still down, or let go just now: the microphone is open, and goes on for the question.
    @Test("nor what the microphone of the shortcut heard already", arguments: [true, false])
    func nobodyElseIsGivenWhatIsHeard(isDown: Bool) async throws {
        await press(at: 0)
        speak(0, 300)
        #expect(await isKept(until: 300))
        if !isDown { release(at: 200) }
        let answer = Ear(try await shared.requests.start(configuration))
        speak(300, 800)
        #expect(await isKept(until: isDown ? 800 : 450))
        await shared.requests.stop()
        if isDown { release(at: 800) }
        #expect(await eventually { answer.isOver })
        #expect(answer.heard == all(300, 800))
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, isDown ? 800 : 450))
    }

    @Test func calledOffNothingIsLeftOfIt() async throws {
        await press(at: 0)
        speak(0, 300)
        #expect(await isKept(until: 300))
        shared.dropTheHold()
        await shared.closeIfUnused()
        #expect(shared.heldUntil == nil)
        let request = try await listenInTurn()
        speak(1_000, 1_100)
        #expect(await eventually { request.heard == all(1_000, 1_100) })
        await shared.requests.stop()
    }

    /// The shortcut goes down again before its turn. The first press ends 250 ms after its release.
    @Test("what a second press says goes after it, and nothing is said twice", arguments: [500, 5_000])
    func goesOnWithTheFirst(second: Int) async throws {
        await press(at: 0)
        speak(0, second)
        #expect(await isKept(until: second))
        release(at: 400)
        await press(at: second, follows: true)
        speak(second, second + 300)
        #expect(await isKept(until: second + 300))
        release(at: second + 50)
        shared.theHoldIsNext()
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        // A little from before each press counts.
        #expect(request.heard == (all(0, 650) + all(max(650, second - 150), second + 300)).map { $0 % 30_000 })
    }

    /// A busy computer brings the sound of the first press after the second one is down.
    @Test func theEndOfTheFirstMayArriveAfterTheSecondPress() async throws {
        await press(at: 0)
        speak(0, 100)
        #expect(await isKept(until: 100))
        release(at: 400)
        await press(at: 2_000, follows: true)
        speak(100, 2_300)
        #expect(await isKept(until: 2_300))
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == (all(0, 650) + all(1_850, 2_300)).map { $0 % 30_000 })
    }

    @Test func aSecondPressForSomethingElseLeavesTheFirstAsItWas() async throws {
        await press(at: 0)
        speak(0, 700)
        #expect(await isKept(until: 700))
        release(at: 400)
        await press(at: 5_000, follows: true)
        speak(5_000, 5_500)
        #expect(await isKept(until: 5_500))
        shared.holdGoesBack()
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 650))
    }

    /// Counted from the release: whoever still talks is there.
    @Test func itIsLateOnlyLongAfterTheRelease() async {
        await press(at: 0)
        speak(0, 100)
        #expect(await isKept(until: 100))
        #expect(!shared.theHoldIsLate(at: moment(90_000)))
        release(at: 1_000)
        #expect(!shared.theHoldIsLate(at: moment(31_000)))
        #expect(shared.theHoldIsLate(at: moment(31_300)))
        await press(at: 40_000, follows: true)
        #expect(!shared.theHoldIsLate(at: moment(90_000)))
    }

    /// The silence between the two presses was heard by nobody, and does not count.
    @Test func twoPressesAreTooLongOnlyTogether() async throws {
        await press(at: 0)
        for second in 0..<70 { device.hear(second * 1_000, second * 1_000 + 1_000) }
        #expect(await isKept(until: 70_000))
        release(at: 69_000)
        await press(at: 300_000, follows: true)
        for second in 300..<340 { device.hear(second * 1_000, second * 1_000 + 1_000) }
        #expect(await isKept(until: 340_000))
        #expect(!shared.lostTheHold)
        for second in 340..<355 { device.hear(second * 1_000, second * 1_000 + 1_000) }
        #expect(await eventually { shared.lostTheHold })
        await press(at: 400_000, follows: true)
        #expect(shared.lostTheHold, "the rest alone would be another request")
    }

    /// A beginning cut off would be another request.
    @Test func whatIsTooLongToKeepIsNotHandedOverInPart() async throws {
        await press(at: 0)
        #expect(!shared.lostTheHold)
        for second in 0...HeldSpeech.seconds { device.hear(second * 1_000, second * 1_000 + 1_000) }
        #expect(await eventually { shared.lostTheHold })
        #expect(shared.heldUntil == nil)
    }

    /// Post-release audio from a long request neither counts toward the limit nor is kept in memory, while late pre-release audio still is.
    @Test func postReleaseAudioNeitherCountsNorStays() async throws {
        await press(at: 0)
        release(at: 1_000)
        // A late chunk from after the release arrives first, then the speech itself from before the release.
        device.hear(1_500, 2_000)
        for second in 2..<140 { device.hear(second * 1_000, second * 1_000 + 1_000) }
        try await Task.sleep(for: .milliseconds(20))
        device.hear(0, 1_000)
        #expect(await isKept(until: 1_000))
        #expect(!shared.lostTheHold)
        #expect(shared.heldUntil == moment(1_000), "nothing after the release is retained")
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 1_000))
    }

    /// A capture opened ahead that ends before joining the wake microphone's timeline still hands what it heard to HeldSpeech.
    @Test func aMicrophoneThatClosesBeforeJoiningStillGivesHeldSpeech() async throws {
        tail.keep(true)
        _ = tail.take(room(0, 80), level: 0.1, from: .wake, keeps: true)
        tail.beginAtThePress(at: moment(100))
        shared.holdBegins()
        await shared.openAhead(configuration)
        // Ahead of the wake microphone's timeline, so it waits in `aside` until the capture closes.
        device.hear(200, 280)
        release(at: 300)
        limits.continuation.yield()
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
        #expect(await isKept(until: 280))
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 80) + all(200, 280))
    }

    /// Three quick presses whose audio arrives only after the third: both gaps where the shortcut was up are excluded, and going back
    /// from the third press removes only the second gap.
    @Test("three quick presses keep every gap where the shortcut was up", arguments: [false, true])
    func threeQuickPressesKeepAllGaps(goesBack: Bool) async throws {
        await press(at: 0)
        speak(0, 100)
        #expect(await isKept(until: 100))
        release(at: 400)
        await press(at: 2_000, follows: true)
        release(at: 2_400)
        await press(at: 4_000, follows: true)
        speak(100, 4_200)
        #expect(await isKept(until: 4_200))
        if goesBack { shared.holdGoesBack() }
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        let expected = goesBack
            ? all(0, 650) + all(1_850, 2_650)
            : all(0, 650) + all(1_850, 2_650) + all(3_850, 4_200)
        #expect(request.heard == expected.map { $0 % 30_000 })
    }

    /// A shortcut pressed and released with zero sound captured never opens a live microphone when its turn comes.
    @Test func aPressLetGoWithoutSoundOpensNoMicrophone() async throws {
        tail.beginAtThePress(at: moment(0))
        shared.holdBegins()
        tail.endAtTheRelease(at: moment(200))
        shared.holdEnds()
        shared.theHoldIsNext()
        #expect(shared.theHoldIsOver)
        let request = try await listenInTurn()
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard.isEmpty)
        #expect(device.opens.isEmpty)
    }

    /// Once dropped (e.g. lock screen), a following press must not revive the hold as a fresh speech.
    @Test func aFollowingPressAfterDropDoesNotReviveTheHold() async throws {
        await press(at: 0)
        speak(0, 300)
        #expect(await isKept(until: 300))
        let dropsBefore = shared.holdDrops
        shared.dropTheHold()
        #expect(shared.holdDrops == dropsBefore + 1)
        await press(at: 1_000, follows: true)
        speak(1_000, 1_200)
        try await Task.sleep(for: .milliseconds(20))
        #expect(shared.heldUntil == nil)
    }
}
