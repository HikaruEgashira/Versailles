import Foundation
import VersaillesCore
import VersaillesPlatform

/// Who a microphone still open is left for when whoever listened to it stops.
public enum MicrophoneHandover: Hashable, Sendable {
    /// The open window after the request, whose own microphone is on the way.
    case nextRequest
    /// The answer said with the shortcut held.
    case heldAnswer
}

/// A microphone that can go on for the next one who listens, instead of closing and opening again.
public protocol HandsOverAudioInput: AudioInput {
    /// ``AudioInput/stop()`` for whoever listens now. The microphone itself goes on for `next`, for a moment at most.
    func stop(leavingItFor next: MicrophoneHandover) async
    /// Opens the microphone while the one who will listen gets ready. ``AudioInput/start(_:)`` with the same configuration
    /// follows, and starts from the first sound; ``AudioInput/stop()`` closes it if it never does.
    func openAhead(_ configuration: AudioInputConfiguration) async
    /// ``AudioInput/start(_:)`` with what our other microphone heard since the request, only to look for "pare" in it.
    func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>
}

public extension HandsOverAudioInput {
    func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        try await start(configuration)
    }
}

/// The microphone of the requests, shared by everybody who listens to it in turn: the request, "pare" and the answers
/// while it runs, and the answer held on the shortcut.
///
/// It is one microphone: who listens changes, and the audio goes on. Nobody listening, it stays open only while the next
/// one is announced (``MicrophoneHandover``, ``openAhead(_:)``), for ``HandoverLimits`` at most.
///
/// What it hears goes through the ``MicrophoneTail``, which joins it to the microphone that waits for the name.
public actor SharedMicrophone {
    /// How long the microphone waits for the next one who listens.
    public struct HandoverLimits: Sendable {
        /// The window's own takes 0.2 s; an answer, its recognizer.
        public var handover: Duration = .milliseconds(700)
        /// Opened at the press, while the pill and the recognizer get ready. Again while the press still waits for them
        /// (``MicrophoneTail``): what was said with it would be lost with the microphone.
        public var ahead: Duration = .seconds(3)
        public init() {}
    }

    private enum Listener { case requests, commands }

    /// The microphone while it is open. Its audio is passed on by one task, off the actor.
    private final class Capture: @unchecked Sendable {
        typealias Output = AsyncThrowingStream<AudioChunk, Error>.Continuation
        let configuration: AudioInputConfiguration
        private let tail: MicrophoneTail
        /// Held while a piece of audio is handed on, so that a change of who listens falls between two pieces.
        private let lock = NSLock()
        private var output: Output?
        private var listener: Listener?
        /// Whether the one who listens gets what the microphone of the name heard too.
        private var hearsBefore: Bool
        /// For an answer, a microphone just opened gives all it hears, at once: nothing is cut or held to follow the one before.
        private var givesItsOwn: Bool
        private let held: HeldSpeech
        /// The held speech goes on with all that this microphone hears, whoever else listens to it.
        private var heldFollows = false
        /// Up to here it was given already, with the held speech.
        private var given: UInt64 = 0

        init(_ configuration: AudioInputConfiguration, tail: MicrophoneTail, held: HeldSpeech, for listener: Listener?, hearsBefore: Bool,
             given: UInt64 = 0, _ output: Output?) {
            self.configuration = configuration
            (self.tail, self.held, self.given) = (tail, held, given)
            self.listener = listener
            self.output = output
            self.hearsBefore = hearsBefore
            givesItsOwn = !hearsBefore
        }

        var hasListener: Bool { lock.withLock { listener != nil } }
        func isFor(_ listener: Listener) -> Bool { lock.withLock { self.listener == listener } }

        /// Somebody listens from now on, first to what waited for them.
        func listen(_ listener: Listener, hearsBefore: Bool, _ output: Output) {
            lock.withLock {
                let kept = listener == .requests ? held.isKeptUntil : nil
                if let kept {
                    given = kept
                } else if listener == .requests, let speech = held.take() {
                    speech.chunks.forEach { output.yield($0) }
                    given = speech.until
                }
                tail.opening(.request, toStop: listener == .commands && hearsBefore, changesHands: true, leavesThePress: kept != nil)
                (self.listener, self.output, self.hearsBefore, givesItsOwn) = (listener, output, hearsBefore, false)
            }
        }

        func stopListening() {
            let before = lock.withLock { () -> Output? in
                defer { (listener, output) = (nil, nil) }
                return output
            }
            before?.finish()
        }

        func pass(_ chunk: AudioChunk) {
            let level = ChunkRMSLevel.level(of: chunk)
            lock.withLock {
                // A request's words are taken by whoever reads them; the others' may be the start of the next request.
                let keeps = switch listener {
                case .requests: false
                case .commands: tail.isKept
                case nil: true
                }
                heldFollows = heldFollows || tail.goesOn(with: .request)
                let heard = tail.take(chunk, level: level, from: .request, keeps: keeps, isRead: listener != nil)
                // Also what an open conversation hears, until the session changes over to who holds the shortcut.
                held.hear(heldFollows ? [MicrophoneTail.Heard(chunk: chunk, level: level, microphone: .request)] : heard)
                if givesItsOwn { output?.yield(chunk) } else { give(heard) }
            }
        }

        func end(_ failure: (any Error)?) {
            let before = lock.withLock { () -> Output? in
                let left = tail.closed(.request)
                // What it heard before it got into the line of the microphones: the shortcut held still gets it.
                held.hear(left)
                if !givesItsOwn { give(left) }
                return output
            }
            before?.finish(throwing: failure)
        }

        /// With the lock held.
        private func give(_ heard: [MicrophoneTail.Heard]) {
            for piece in heard where hearsBefore || piece.microphone == .request {
                if let piece = piece.since(given) { output?.yield(piece.chunk) }
            }
        }
    }

    private let base: any AudioInput
    private let tail: MicrophoneTail
    private let mayOpen: @Sendable () -> Bool
    private let limits: HandoverLimits
    private let sleep: @Sendable (Duration) async throws -> Void

    private let held = HeldSpeech()
    /// Who listens to a held speech that was over before its turn came: no microphone is open for it.
    private var replay: Capture.Output?
    private var capture: Capture?
    /// Closes a microphone nobody came to listen to.
    private var waiting: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var ahead: Task<Void, Never>?
    private var isOpening = false

    /// `mayOpen`: whether the person already allowed the microphone. ``openAhead(_:)`` never asks for it.
    public init(
        _ base: any AudioInput, tail: MicrophoneTail, mayOpen: @escaping @Sendable () -> Bool = { true },
        limits: HandoverLimits = HandoverLimits(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.base = base
        self.tail = tail
        self.mayOpen = mayOpen
        self.limits = limits
        self.sleep = sleep
    }

    /// For the words of a request or of an answer: with what another microphone heard just before.
    public nonisolated var requests: any HandsOverAudioInput { Input(microphone: self, listener: .requests, base: base) }
    /// For "pare" and the answers while a request runs. It hears only what this microphone heard, from its opening on: a word
    /// said before a question is no answer to it (but see ``HandsOverAudioInput/startToStop(_:)``). What it hears stays in the ``MicrophoneTail`` for the next request.
    public nonisolated var commands: any HandsOverAudioInput { Input(microphone: self, listener: .commands, base: base) }

    private struct Input: HandsOverAudioInput {
        let microphone: SharedMicrophone
        let listener: Listener
        let base: any AudioInput

        var level: AsyncStream<Float> { base.level }
        var latency: Duration { base.latency }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            try await microphone.start(config, for: listener, hearsBefore: listener == .requests)
        }
        func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            try await microphone.start(configuration, for: listener, hearsBefore: true)
        }
        func stop() async { await microphone.stop(listener) }
        func stop(leavingItFor next: MicrophoneHandover) async { await microphone.stop(listener, leavingItFor: next) }
        func openAhead(_ configuration: AudioInputConfiguration) async { await microphone.openAhead(configuration) }
    }

    // MARK: - Who listens

    private func start(_ configuration: AudioInputConfiguration, for listener: Listener, hearsBefore: Bool) async throws
        -> AsyncThrowingStream<AudioChunk, Error> {
        if let ahead { await ahead.value }
        // A held speech comes in one go too, however long it is.
        let isHeld = listener == .requests && held.until != nil
        let (stream, output) = AsyncThrowingStream<AudioChunk, Error>.makeStream(
            bufferingPolicy: isHeld ? .unbounded : .bufferingNewest(MicrophoneTail.piecesWaiting))
        if let capture, !capture.hasListener {
            if capture.configuration == configuration {
                stopWaiting()
                capture.listen(listener, hearsBefore: hearsBefore, output)
                return stream
            }
            await close(capture)
        }
        // From here on: what opens ahead meanwhile would open a second one, which closes this one.
        isOpening = true
        defer { isOpening = false }
        await closing?.value
        let speech = listener == .requests && capture == nil ? held.take() : nil
        speech?.chunks.forEach { output.yield($0) }
        if speech?.isWhole == true {
            replay = output
            return stream
        }
        try await open(configuration, for: listener, hearsBefore: hearsBefore, given: speech?.until ?? 0, output)
        return stream
    }

    private func open(_ configuration: AudioInputConfiguration, for listener: Listener?, hearsBefore: Bool = true, given: UInt64 = 0,
                      _ output: Capture.Output?) async throws {
        isOpening = true
        defer { isOpening = false }
        // One that is open already goes on, and this start fails.
        let kept = listener == .requests ? held.isKeptUntil : nil
        if capture == nil { tail.opening(.request, toStop: listener == .commands && hearsBefore, leavesThePress: kept != nil) }
        let chunks: AsyncThrowingStream<AudioChunk, Error>
        do {
            chunks = try await base.start(configuration)
        } catch {
            if capture == nil { tail.closed(.request) }
            throw error
        }
        let capture = Capture(configuration, tail: tail, held: held, for: listener, hearsBefore: hearsBefore, given: kept ?? given, output)
        self.capture = capture
        Task { [weak self, tail] in
            var failure: (any Error)?
            do {
                for try await chunk in chunks {
                    capture.pass(chunk)
                    if !capture.hasListener, tail.goesOn(with: .wake) { await self?.gaveUp(on: capture) }
                }
            } catch {
                failure = error
            }
            capture.end(failure)
            await self?.ended(capture)
        }
    }

    private func stop(_ listener: Listener) async {
        if listener == .requests, let replay {
            self.replay = nil
            return replay.finish()
        }
        guard let capture else {
            // Nothing opened here: one that is still opening, for whoever asks.
            if ahead == nil { await base.stop() }
            return
        }
        // Somebody else listens by now.
        guard !capture.hasListener || capture.isFor(listener) else { return }
        if capture.isFor(listener), held.needsTheMicrophone { return leave(capture) }
        await close(capture)
    }

    private func stop(_ listener: Listener, leavingItFor next: MicrophoneHandover) async {
        guard let capture, capture.isFor(listener) else { return await stop(listener) }
        if held.needsTheMicrophone { return leave(capture) }
        // For the open window only with one to come, and never through a reply: what is heard then is the reply.
        if next == .nextRequest, !tail.isKept || tail.isHearingTheAssistant { return await close(capture) }
        capture.stopListening()
        wait(limits.handover, for: capture)
    }

    /// To who holds the shortcut, and still waits for their turn.
    private func leave(_ capture: Capture) {
        capture.stopListening()
        wait(limits.ahead, for: capture)
    }

    // MARK: - What is said with the shortcut held

    /// The shortcut went down: all that is heard from now on is kept for ``theHoldIsNext()``, whatever happens meanwhile. After
    /// ``MicrophoneTail/beginAtThePress(at:)``.
    /// `follows`: what the press before left waiting is said first, and this goes on with it.
    public nonisolated func holdBegins(follows: Bool = false) { held.begin(follows: follows) { tail.sinceThePress() } }
    /// That press was for something else: only what was said before still waits.
    public nonisolated func holdGoesBack() { held.goBack() }
    /// What was said waited so long for its turn that it is asked about before it is done (``LateRequest``).
    public nonisolated func theHoldIsLate(at moment: UInt64) -> Bool { held.isLate(at: moment) }
    /// It came up. After ``MicrophoneTail/endAtTheRelease(at:)``.
    public nonisolated func holdEnds() { if let ends = tail.endOfThePress { held.end(at: ends) } }
    /// Nothing said with it is for anybody any more.
    public nonisolated func dropTheHold() { held.drop() }
    /// Who listens to the requests next does it for what is said with it: they hear it from the press on. False: their turn did not come
    /// after all, and whoever listens next may ask something else.
    public nonisolated func theHoldIsNext(_ isNext: Bool = true) { held.isNext(isNext) }
    /// All of it was said already: who listens next hears nobody that still talks, and may have no microphone open.
    public nonisolated var theHoldIsOver: Bool { held.isOver }
    /// It waited for too long, and can no longer be handed over.
    public nonisolated var lostTheHold: Bool { held.wasLost }
    /// How many times the held speech was dropped (for example when the screen locked).
    public nonisolated var holdDrops: UInt64 { held.dropCount }
    nonisolated var heldUntil: UInt64? { held.until }

    // MARK: - Open, with nobody listening yet

    public func openAhead(_ configuration: AudioInputConfiguration) async {
        // Called off before its turn came: the shortcut is up, and it would open with nobody holding it.
        guard !Task.isCancelled, mayOpen(), ahead == nil, !isOpening else { return }
        if let capture {
            // Left open a moment ago: the same one goes on.
            if !capture.hasListener, capture.configuration == configuration { wait(limits.ahead, for: capture) }
            return
        }
        let task = Task { [closing] in
            await closing?.value
            // The one who will listen opens it again, and says why it does not open.
            try? await open(configuration, for: nil, nil)
            if let capture { wait(limits.ahead, for: capture) }
            ahead = nil
        }
        ahead = task
        await task.value
    }

    /// Closes a microphone that nobody listens to: the request will not come after all.
    public func closeIfUnused() async {
        if let ahead { await ahead.value }
        guard let capture, !capture.hasListener else { return }
        await close(capture)
    }

    /// Closes it whoever listens: a capture that outlived its session would keep the next one from opening.
    public func closeOrphan() async {
        if let ahead { await ahead.value }
        guard let capture else {
            let task = Task { [base] in await base.stop() }
            closing = task
            return await task.value
        }
        // Left open for the next one, which is coming.
        if capture.hasListener { await close(capture) }
    }

    /// `again`: how many times more, while the next one waits for its sound (``gaveUp(on:again:isLast:)``).
    private func wait(_ limit: Duration, for capture: Capture, again: Int = SharedMicrophone.waitsForItsSound, isLast: Bool = false) {
        waiting?.cancel()
        waiting = Task { [weak self, sleep] in
            guard (try? await sleep(limit)) != nil, !Task.isCancelled else { return }
            await self?.timedOut(on: capture, after: limit, again: again, isLast: isLast)
        }
    }

    private func timedOut(on capture: Capture, after limit: Duration, again: Int, isLast: Bool = false) async {
        // A press whose hold was let go keeps its speech here: the microphone closes once its last sound is in (``gaveUp``).
        if self.capture === capture, !capture.hasListener, tail.isAwaited, !held.wasLetGo {
            return wait(limit, for: capture, again: again, isLast: isLast)
        }
        await gaveUp(on: capture, again: again, isLast: isLast)
    }

    /// With the first, about 5 s: later than that, neither of the two microphones brings anything any more.
    private static let waitsForItsSound = 7

    private func gaveUp(on capture: Capture, again: Int = 0, isLast: Bool = false) async {
        guard self.capture === capture, !capture.hasListener else { return }
        // Behind the next one, which hears already: closed now, what was said in between would be lost.
        if again > 0, tail.waits(for: .request) { return wait(limits.handover, for: capture, again: again - 1, isLast: isLast) }
        // With the shortcut up, only its last sound is still to come: a microphone that died would never bring it.
        if held.needsTheMicrophone, !isLast { return wait(limits.ahead, for: capture, isLast: held.wasLetGo) }
        await close(capture)
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func close(_ capture: Capture) async {
        guard self.capture === capture else { return }
        self.capture = nil
        stopWaiting()
        let task = Task { [base] in await base.stop() }
        closing = task
        await task.value
    }

    /// It ended by itself: the device went away.
    private func ended(_ capture: Capture) {
        guard self.capture === capture else { return }
        self.capture = nil
        stopWaiting()
    }
}
